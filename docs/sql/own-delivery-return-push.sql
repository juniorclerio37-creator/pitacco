-- Staged after own-delivery-return-workflow.sql. Separate urgent return outbox.
-- Existing guarded courier-push scheduler provides retry; no secret exposed.
begin;
create table if not exists pitacco_private.own_return_push_outbox(
 delivery_id uuid primary key references pitacco_private.own_delivery_returns(delivery_id) on delete restrict,
 event_id uuid not null unique default gen_random_uuid(),
 available_at timestamptz not null default clock_timestamp(),
 expires_at timestamptz not null default clock_timestamp()+interval '10 minutes',
 attempts integer not null default 0,
 claimed_token text, sent_at timestamptz
);
alter table pitacco_private.own_return_push_outbox enable row level security;
revoke all on pitacco_private.own_return_push_outbox from public,anon,authenticated,service_role;
create or replace function pitacco_private.enqueue_own_return_push()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if new.reason='customer_cancelled' and new.state='returning' then
  insert into pitacco_private.own_return_push_outbox(delivery_id) values(new.delivery_id) on conflict(delivery_id) do nothing;
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.enqueue_own_return_push() from public,anon,authenticated,service_role;
drop trigger if exists own_return_push_enqueue on pitacco_private.own_delivery_returns;
create trigger own_return_push_enqueue after insert or update of state on pitacco_private.own_delivery_returns for each row execute function pitacco_private.enqueue_own_return_push();
create or replace function public.pitacco_claim_own_return_push()
returns table(event_id uuid,token text) language plpgsql security definer set search_path='' as $f$
begin
 if not exists(select 1 from pitacco_private.courier_push_settings where enabled) then return;end if;
 return query with ready as (
 select q.delivery_id,p.token from pitacco_private.own_return_push_outbox q
 join pitacco_private.own_delivery_returns r on r.delivery_id=q.delivery_id and r.state='returning' and r.reason='customer_cancelled'
 join public.deliveries d on d.id=r.delivery_id and d.store_id=r.store_id and d.courier_id=r.courier_id and d.logistics_provider='loja' and d.collected_at is not null and d.status='cancelada'
 join public.orders o on o.id=r.order_id and o.store_id=r.store_id and o.status='cancelled'
 join public.couriers c on c.id=r.courier_id and c.store_id=r.store_id and c.active and c.fleet_type='propria'
 join pitacco_private.courier_push_device p on p.courier_id=c.id and p.expires_at>now()
 join public.pitacco_courier_auth_state a on a.user_id=c.user_id and a.store_id=c.store_id and not a.must_change_password
 join auth.sessions s on s.id=p.session_id and s.user_id=c.user_id and s.created_at>=a.credentials_issued_at and (s.not_after is null or s.not_after>now())
 join auth.users u on u.id=c.user_id and (u.banned_until is null or u.banned_until<=now())
 where q.sent_at is null and q.expires_at>now() and q.available_at<=now() and q.attempts<5
 order by q.available_at limit 15 for update of q skip locked
 ) update pitacco_private.own_return_push_outbox q set attempts=q.attempts+1,available_at=clock_timestamp()+interval '25 seconds',claimed_token=ready.token from ready where q.delivery_id=ready.delivery_id returning q.event_id,ready.token;
end $f$;
create or replace function public.pitacco_finish_own_return_push(p_event uuid,p_token text,p_result text)
returns void language plpgsql security definer set search_path='' as $f$
begin
 if p_result is null or p_result not in ('sent','invalid','rejected') then return;end if;
 update pitacco_private.own_return_push_outbox q set sent_at=clock_timestamp(),claimed_token=null where q.event_id=p_event and q.claimed_token=p_token and q.sent_at is null;
 if found and p_result='invalid' then delete from pitacco_private.courier_push_device where token=p_token;end if;
end $f$;
revoke all on function public.pitacco_claim_own_return_push(),public.pitacco_finish_own_return_push(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_claim_own_return_push(),public.pitacco_finish_own_return_push(uuid,text,text) to service_role;
commit;
