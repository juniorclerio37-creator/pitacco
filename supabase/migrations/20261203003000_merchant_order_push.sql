-- Independent merchant FCM registration/outbox. No scheduler or production enablement.
begin;
create table if not exists pitacco_private.merchant_push_settings(
 singleton boolean primary key default true check(singleton),enabled boolean not null default false
);
insert into pitacco_private.merchant_push_settings(singleton) values(true) on conflict do nothing;
create table if not exists pitacco_private.merchant_push_devices(
 device_id uuid primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 session_id uuid not null,
 token text not null unique check(length(token) between 32 and 4096),
 registration_id uuid not null unique default gen_random_uuid(),
 expires_at timestamptz not null
);
create index if not exists merchant_push_store_idx on pitacco_private.merchant_push_devices(store_id);
create table if not exists pitacco_private.merchant_push_outbox(
 event_id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete cascade,
 registration_id uuid not null references pitacco_private.merchant_push_devices(registration_id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 created_at timestamptz not null,
 expires_at timestamptz not null,
 available_at timestamptz not null default now(),
 attempts integer not null default 0,
 finished_at timestamptz,
 unique(order_id,registration_id)
);
create index if not exists merchant_push_ready_idx on pitacco_private.merchant_push_outbox(available_at) where finished_at is null;
alter table pitacco_private.merchant_push_settings enable row level security;
alter table pitacco_private.merchant_push_devices enable row level security;
alter table pitacco_private.merchant_push_outbox enable row level security;
revoke all on pitacco_private.merchant_push_settings,pitacco_private.merchant_push_devices,pitacco_private.merchant_push_outbox from public,anon,authenticated;

-- Explicit membership and live session are checked again at dispatch.
create or replace function pitacco_private.merchant_push_session_valid(p_user uuid,p_store uuid,p_session uuid)
returns boolean language sql stable security definer set search_path='' as $valid$
 select exists(select 1 from auth.sessions se join auth.users u on u.id=se.user_id
 where se.id=p_session and se.user_id=p_user and (u.banned_until is null or u.banned_until<=now()))
 and (exists(select 1 from public.store_members m where m.store_id=p_store and m.user_id=p_user and m.role='gestor')
 or exists(select 1 from public.profiles p where p.id=p_user and p.role='admin'))
$valid$;
revoke all on function pitacco_private.merchant_push_session_valid(uuid,uuid,uuid) from public,anon,authenticated;

create or replace function public.pitacco_register_merchant_push(p_store uuid,p_device uuid,p_token text)
returns jsonb language plpgsql security definer set search_path='' as $register$
declare actor uuid:=auth.uid(); session uuid; reg pitacco_private.merchant_push_devices%rowtype;
begin
 if actor is null or p_device is null or p_store is null or not public.is_store_manager(p_store) then
  raise exception 'Acesso não autorizado' using errcode='42501';end if;
 session:=nullif(auth.jwt()->>'session_id','')::uuid;
 if not pitacco_private.merchant_push_session_valid(actor,p_store,session) then
  raise exception 'Sessão inválida' using errcode='42501';end if;
 if p_token is null or length(p_token) not between 32 and 4096 or p_token !~ '^[A-Za-z0-9:_-]+$' then
  raise exception 'Token inválido' using errcode='22023';end if;
 if not exists(select 1 from pitacco_private.merchant_push_settings where enabled) then
  raise exception 'Notificações do lojista ainda indisponíveis';end if;
 -- Serialize same-device/token registrations; different account/store must
 -- revoke the old registration and queued events, never reuse its identifier.
 perform pg_advisory_xact_lock(82351);
 delete from pitacco_private.merchant_push_devices d where (d.device_id=p_device or d.token=p_token)
 and (d.device_id<>p_device or d.token<>p_token or d.user_id<>actor or d.store_id<>p_store or d.session_id<>session);
 insert into pitacco_private.merchant_push_devices(device_id,user_id,store_id,session_id,token,expires_at)
 values(p_device,actor,p_store,session,p_token,now()+interval '24 hours')
 on conflict(device_id) do update set expires_at=excluded.expires_at
 returning * into reg;
 return jsonb_build_object('registration_id',reg.registration_id,'expires_ms',floor(extract(epoch from reg.expires_at)*1000)::bigint);
end $register$;
create or replace function public.pitacco_unregister_merchant_push(p_device uuid,p_registration uuid)
returns void language plpgsql security definer set search_path='' as $unregister$
begin
 delete from pitacco_private.merchant_push_devices d where d.device_id=p_device and d.registration_id=p_registration
 and d.user_id=auth.uid() and d.session_id::text=auth.jwt()->>'session_id';
end $unregister$;

create or replace function pitacco_private.enqueue_merchant_push()
returns trigger language plpgsql security definer set search_path='' as $enqueue$
begin
 if new.created_at<now()-interval '2 minutes' or not exists(select 1 from pitacco_private.merchant_push_settings where enabled) then return new;end if;
 insert into pitacco_private.merchant_push_outbox(order_id,registration_id,store_id,created_at,expires_at)
 select new.id,d.registration_id,new.store_id,new.created_at,now()+interval '3 minutes'
 from pitacco_private.merchant_push_devices d where d.store_id=new.store_id and d.expires_at>now()
 and pitacco_private.merchant_push_session_valid(d.user_id,d.store_id,d.session_id)
 on conflict(order_id,registration_id) do nothing;
 return new;
end $enqueue$;
revoke all on function pitacco_private.enqueue_merchant_push() from public,anon,authenticated;
drop trigger if exists pitacco_enqueue_merchant_push on public.orders;
create trigger pitacco_enqueue_merchant_push after insert on public.orders for each row execute function pitacco_private.enqueue_merchant_push();

create or replace function public.pitacco_claim_merchant_push()
returns table(event_id uuid,token text,registration_id uuid,store_id uuid,order_id uuid,created_ms bigint)
language plpgsql security definer set search_path='' as $claim$
begin
 if not exists(select 1 from pitacco_private.merchant_push_settings where enabled) then return;end if;
 delete from pitacco_private.merchant_push_outbox o where o.expires_at<now()-interval '24 hours';
 delete from pitacco_private.merchant_push_devices d where d.expires_at<now();
 return query with ready as (
 select o.event_id,d.token from pitacco_private.merchant_push_outbox o
 join pitacco_private.merchant_push_devices d on d.registration_id=o.registration_id and d.store_id=o.store_id and d.expires_at>now()
 join public.orders ord on ord.id=o.order_id and ord.store_id=o.store_id
 where o.finished_at is null and o.expires_at>now() and o.available_at<=now() and o.attempts<3
 and ord.status<>'cancelled' and pitacco_private.merchant_push_session_valid(d.user_id,d.store_id,d.session_id)
 order by o.available_at limit 20 for update of o skip locked
 ) update pitacco_private.merchant_push_outbox o set attempts=o.attempts+1,available_at=now()+interval '25 seconds'
 from ready where o.event_id=ready.event_id
 returning o.event_id,ready.token,o.registration_id,o.store_id,o.order_id,floor(extract(epoch from o.created_at)*1000)::bigint;
end $claim$;
create or replace function public.pitacco_finish_merchant_push(p_event uuid,p_token text,p_result text)
returns void language plpgsql security definer set search_path='' as $finish$
begin
 if p_result not in ('sent','invalid','rejected') then return;end if;
 if p_result='invalid' then
  delete from pitacco_private.merchant_push_devices d using pitacco_private.merchant_push_outbox o
  where o.event_id=p_event and o.registration_id=d.registration_id and d.token=p_token;
 else
  update pitacco_private.merchant_push_outbox o set finished_at=now()
  from pitacco_private.merchant_push_devices d where o.event_id=p_event and o.registration_id=d.registration_id
  and d.token=p_token and o.finished_at is null;
 end if;
end $finish$;
revoke all on function public.pitacco_register_merchant_push(uuid,uuid,text),public.pitacco_unregister_merchant_push(uuid,uuid),public.pitacco_claim_merchant_push(),public.pitacco_finish_merchant_push(uuid,text,text) from public,anon,authenticated;
grant execute on function public.pitacco_register_merchant_push(uuid,uuid,text),public.pitacco_unregister_merchant_push(uuid,uuid) to authenticated;
grant execute on function public.pitacco_claim_merchant_push(),public.pitacco_finish_merchant_push(uuid,text,text) to service_role;
notify pgrst,'reload schema';
commit;
