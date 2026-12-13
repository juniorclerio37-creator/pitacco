-- Keep acceptance authoritative even if print generation fails. The admitted
-- order is the durable source; no receipt is copied into a new outbox.
-- Explicit activation only after the independent host timer is installed.
begin;
set local lock_timeout='4s';
create table if not exists pitacco_private.food99_async_print_control(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp()
);
create table if not exists pitacco_private.food99_async_print_attempts(
 order_id uuid not null references public.orders(id) on delete cascade,
 lane text not null check(lane in ('windows','android')),
 state text not null default 'pending' check(state in ('pending','done','expired')),
 attempts integer not null default 0,
 retry_at timestamptz not null default clock_timestamp(),
 last_sqlstate text check(last_sqlstate is null or last_sqlstate ~ '^[A-Z0-9]{5}$'),
 primary key(order_id,lane)
);
alter table pitacco_private.food99_async_print_control enable row level security;
alter table pitacco_private.food99_async_print_attempts enable row level security;
revoke all on pitacco_private.food99_async_print_control,pitacco_private.food99_async_print_attempts from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_async_print_enabled(p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $enabled$
 select p_store='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid and exists(
 select 1 from pitacco_private.food99_async_print_control where store_id=p_store and enabled)
$enabled$;
revoke all on function pitacco_private.food99_async_print_enabled(uuid) from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_async_android_print(p_order uuid)
returns void language plpgsql security invoker set search_path='' as $android$
declare v_sector text; v_source uuid; o public.orders%rowtype;
begin
 select * into o from public.orders where id=p_order;
 if not found then return;end if;
 -- Fast exit on stores with no enabled Android route.
 if o.status<>'accepted' or o.accepted_at is null or not exists(
 select 1 from pitacco_private.device_print_routes r join pitacco_private.android_print_pilot p on p.store_id=r.store_id and p.enabled
 where r.store_id=o.store_id and r.platform='android' and r.enabled and o.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 ) then return;end if;
 if not pitacco_private.device_print_order_current(o.id,o.store_id,clock_timestamp()) then return;end if;
 -- Only a first eligible order/sector snapshot creates deliveries. Later
 -- receipt/status changes cannot replay or expand the historical recipients.
 for v_sector in select distinct r.sector from pitacco_private.device_print_routes r where r.store_id=o.store_id and r.platform='android' and r.enabled and o.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 loop
  v_source:=null;
  insert into pitacco_private.device_print_sources(store_id,order_id,sector,receipt)
  values(o.store_id,o.id,v_sector,coalesce(o.receipt,'{}'::jsonb)||jsonb_build_object('source',o.source,'total',coalesce(o.receipt->'total',to_jsonb(o.gross))))
  on conflict(order_id,sector) do nothing returning id into v_source;
  if v_source is not null then
   insert into pitacco_private.device_print_deliveries(source_job_id,store_id,device_id,sector,width)
   select v_source,o.store_id,r.device_id,v_sector,r.width from pitacco_private.device_print_routes r
   where r.store_id=o.store_id and r.platform='android' and r.sector=v_sector and r.enabled and o.accepted_at>=r.enabled_since
   and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
   on conflict(source_job_id,device_id) do nothing;
  end if;
 end loop;
 return;
end $android$;
revoke all on function pitacco_private.food99_async_android_print(uuid) from public,anon,authenticated,service_role;

-- Do not overwrite the live independent Android rules. Refuse unexpected
-- definitions; prior pilot/sandbox and other channels remain unchanged.
do $patch$
declare f text; body text;
 old_body constant text:=$original$
declare v_sector text; v_source uuid;
begin
 -- Fast exit on stores with no enabled Android route.
 if new.status<>'accepted' or new.accepted_at is null or not exists(
 select 1 from pitacco_private.device_print_routes r join pitacco_private.android_print_pilot p on p.store_id=r.store_id and p.enabled
 where r.store_id=new.store_id and r.platform='android' and r.enabled and new.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 ) then return new;end if;
 if not pitacco_private.device_print_order_current(new.id,new.store_id,clock_timestamp()) then return new;end if;
 -- Only a first eligible order/sector snapshot creates deliveries. Later
 -- receipt/status changes cannot replay or expand the historical recipients.
 for v_sector in select distinct r.sector from pitacco_private.device_print_routes r where r.store_id=new.store_id and r.platform='android' and r.enabled and new.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 loop
  v_source:=null;
  insert into pitacco_private.device_print_sources(store_id,order_id,sector,receipt)
  values(new.store_id,new.id,v_sector,coalesce(new.receipt,'{}'::jsonb)||jsonb_build_object('source',new.source,'total',coalesce(new.receipt->'total',to_jsonb(new.gross))))
  on conflict(order_id,sector) do nothing returning id into v_source;
  if v_source is not null then
   insert into pitacco_private.device_print_deliveries(source_job_id,store_id,device_id,sector,width)
   select v_source,new.store_id,r.device_id,v_sector,r.width from pitacco_private.device_print_routes r
   where r.store_id=new.store_id and r.platform='android' and r.sector=v_sector and r.enabled and new.accepted_at>=r.enabled_since
   and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
   on conflict(source_job_id,device_id) do nothing;
  end if;
 end loop;
 return new;
end $original$;
 android_guard constant text:=$guard$ if new.source='99food' and new.receipt->>'environment'='production' and pitacco_private.food99_async_print_enabled(new.store_id) then return new;end if;$guard$;
 win_guard constant text:=$guard$  if pitacco_private.food99_async_print_enabled(o.store_id) then return new;end if;$guard$;
 recovered_guard constant text:=$guard$ if new.source='99food' and new.receipt->>'environment'='production' and pitacco_private.food99_async_print_enabled(new.store_id) then return new;end if;$guard$;
begin
 select prosrc into strict body from pg_proc where oid='pitacco_private.fanout_device_print()'::regprocedure;
 f:=pg_get_functiondef('pitacco_private.fanout_device_print()'::regprocedure);
 if strpos(f,android_guard)=0 then
  if btrim(body) is distinct from btrim(old_body) then raise exception '99FOOD_ANDROID_PRINT_DEFINITION_UNEXPECTED';end if;
  execute replace(f,E'begin\n -- Fast exit',E'begin\n'||android_guard||E'\n -- Fast exit');
 end if;
 f:=pg_get_functiondef('pitacco_private.food99_production_action_effects()'::regprocedure);
 if strpos(f,win_guard)=0 then
  if strpos(f,'  insert into public.print_jobs(')=0 or strpos(f,'elsif new.action=''ready''')=0 then raise exception '99FOOD_WINDOWS_PRINT_DEFINITION_UNEXPECTED';end if;
  execute replace(f,'  insert into public.print_jobs(',win_guard||E'\n  insert into public.print_jobs(');
 end if;
 f:=pg_get_functiondef('pitacco_private.food99_recovered_print_trigger()'::regprocedure);
 if strpos(f,recovered_guard)=0 then
  if strpos(f,E'begin\n if new.source=')=0 then raise exception '99FOOD_RECOVERED_PRINT_DEFINITION_UNEXPECTED';end if;
  execute replace(f,E'begin\n if new.source=',E'begin\n'||recovered_guard||E'\n if new.source=');
 end if;
end $patch$;

create or replace function pitacco_private.food99_async_print_tick()
returns text language plpgsql security invoker set search_path='' as $tick$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9'; cutoff timestamptz;
 o public.orders%rowtype; candidate uuid; lane_name text; code text;
begin
 select cutover_at into cutoff from pitacco_private.food99_async_print_control where store_id=s and enabled;
 if not found then return 'disabled';end if;
 -- Serialize only print workers, never admission or action workers.
 if not pg_try_advisory_xact_lock(hashtextextended('food99-async-print',0)) then return 'busy';end if;
 select p.id,l.lane into candidate,lane_name
 from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id and a.provider_order_id=p.receipt->>'external_order_id'
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id and g.enabled and p.created_at>=g.cutover_at
 cross join (values ('windows'::text),('android'::text)) l(lane)
 left join pitacco_private.food99_async_print_attempts j on j.order_id=p.id and j.lane=l.lane
 where p.store_id=s and p.source='99food' and p.accepted_at>=cutoff
 and p.receipt->>'environment'='production' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and (j.order_id is null or (j.state='pending' and j.retry_at<=clock_timestamp()))
 order by (p.accepted_at<now()-interval '5 minutes'),p.accepted_at,l.lane
 limit 1 for update of p skip locked;
 if not found then return 'idle';end if;
 select * into strict o from public.orders where id=candidate;
 insert into pitacco_private.food99_async_print_attempts(order_id,lane) values(o.id,lane_name) on conflict do nothing;
 if o.status<>'accepted' or o.preparation_status is distinct from 'preparing'
 or o.accepted_at not between now()-interval '5 minutes' and now()+interval '1 minute'
 or exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('entregue','cancelada')) then
  update pitacco_private.food99_async_print_attempts set state='expired' where order_id=o.id and lane=lane_name;
  return 'expired';
 end if;
 begin
  -- Keep the same configured routes and print job deduplication. Existing
  -- current-order / preference / device permits still govern actual printing.
  if lane_name='windows' then
   if exists(select 1 from pitacco_private.food99_production_pilot g where g.store_id=s and g.print_enabled and g.enabled and o.accepted_at>=g.cutover_at)
   and (o.receipt->'provider_recovered_accepted'='true'::jsonb and o.receipt ? 'provider_accept_confirmed_at'
    or exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.store_id=s and a.action='confirm' and a.state='committed' and a.provider_status=200 and a.provider_errno=0)) then
    insert into public.print_jobs(store_id,order_id,sector,printer,width,copy_no,receipt,receipt_text,request_id)
    select o.store_id,o.id,p.sector,p.printer,p.width,n,
     o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'),
     public.dg_receipt_text(o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'))
      ||'Setor: '||public.dg_clean_text(p.sector)||' Via: '||n::text||chr(10),
     '00000000-0000-0000-0000-000000000000'::uuid
    from public.print_sectors p cross join lateral generate_series(1,p.copies) n
    where p.store_id=s and p.enabled and (cardinality(p.sources)=0 or '99food'=any(p.sources))
    and not exists(select 1 from public.print_jobs j where j.order_id=o.id and j.sector=p.sector and j.copy_no=n)
    on conflict do nothing;
   end if;
  else
   perform pitacco_private.food99_async_android_print(o.id);
  end if;
 exception when others then
  get stacked diagnostics code=returned_sqlstate;
  update pitacco_private.food99_async_print_attempts set attempts=attempts+1,retry_at=clock_timestamp()+interval '10 seconds',last_sqlstate=code
  where order_id=o.id and lane=lane_name;
  return 'retry';
 end;
 update pitacco_private.food99_async_print_attempts set state='done',attempts=attempts+1,last_sqlstate=null where order_id=o.id and lane=lane_name;
 return 'done';
end $tick$;
revoke all on function pitacco_private.food99_async_print_tick() from public,anon,authenticated,service_role;
commit;
