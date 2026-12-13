-- Recover the missing Windows print fanout for independently verified,
-- already-accepted production orders. Preserve the normal confirm journal
-- trigger, Android fanout, configured routes, and all existing job states.
begin;
create or replace function pitacco_private.food99_recovered_print(p_order uuid)
returns integer language plpgsql security definer set search_path='' as $print$
declare o public.orders%rowtype; n integer;
begin
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 and a.provider_order_id=p.receipt->>'external_order_id'
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id
 and g.enabled and g.print_enabled and p.created_at>=g.cutover_at
 where p.id=p_order and p.source='99food' and p.status='accepted'
 and p.preparation_status='preparing' and p.accepted_at>=g.cutover_at
 and p.accepted_at between now()-interval '5 minutes' and now()+interval '1 minute'
 and p.receipt->>'environment'='production'
 and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and p.receipt->'provider_status'='200'::jsonb
 and p.receipt->'provider_recovered_accepted'='true'::jsonb
 and p.receipt ? 'provider_accept_confirmed_at'
 and not exists(select 1 from public.deliveries d where d.order_id=p.id)
 for update of p;
 if not found then return 0;end if;
 insert into public.print_jobs(store_id,order_id,sector,printer,width,copy_no,receipt,receipt_text,request_id)
 select o.store_id,o.id,s.sector,s.printer,s.width,v.copy_no,
 o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'),
 public.dg_receipt_text(o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'))
 ||'Setor: '||public.dg_clean_text(s.sector)||' Via: '||v.copy_no::text||chr(10),
 '00000000-0000-0000-0000-000000000000'::uuid
 from public.print_sectors s cross join lateral generate_series(1,s.copies) v(copy_no)
 where s.store_id=o.store_id and s.enabled and (cardinality(s.sources)=0 or '99food'=any(s.sources))
 and not exists(select 1 from public.print_jobs j where j.order_id=o.id and j.sector=s.sector and j.copy_no=v.copy_no)
 on conflict do nothing;
 get diagnostics n=row_count;
 return n;
end $print$;
revoke all on function pitacco_private.food99_recovered_print(uuid) from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_recovered_print_trigger()
returns trigger language plpgsql security definer set search_path='' as $trigger$
begin
 if new.source='99food' and new.status='accepted'
 and old.status is distinct from 'accepted'
 and new.receipt->'provider_recovered_accepted'='true'::jsonb then
 perform pitacco_private.food99_recovered_print(new.id);
 end if;
 return new;
end $trigger$;
revoke all on function pitacco_private.food99_recovered_print_trigger() from public,anon,authenticated,service_role;
drop trigger if exists food99_recovered_print_trigger on public.orders;
create trigger food99_recovered_print_trigger after update of status on public.orders
 for each row execute function pitacco_private.food99_recovered_print_trigger();
-- Only recent accepted/preparing orders; never reset or replay existing jobs.
select coalesce(sum(pitacco_private.food99_recovered_print(o.id)),0) as novas_vias_recuperadas
from public.orders o where o.source='99food' and o.status='accepted'
 and o.preparation_status='preparing' and o.accepted_at>=now()-interval '5 minutes'
 and o.receipt->'provider_recovered_accepted'='true'::jsonb;
commit;
