-- Explicit isolated pilot for Windows printing after official 99Food acceptance.
-- Android uses the existing independent device fanout. No printer is enabled
-- by this script and no historical order is backfilled.
begin;
create table if not exists pitacco_private.food99_print_pilots(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_print_pilots enable row level security;
revoke all on pitacco_private.food99_print_pilots from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_enqueue_confirmed_print()
returns trigger language plpgsql security definer set search_path='' as $print$
declare o public.orders%rowtype;
begin
 if new.action<>'confirm' or new.state<>'committed' or old.state='committed'
 or new.provider_status is distinct from 200 then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_print_pilots g on g.store_id=p.store_id and g.enabled and p.created_at>=g.cutover_at
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food'
 and p.request_id=new.request_id and p.status='accepted' and p.preparation_status='preparing'
 and p.accepted_at>=g.cutover_at and p.accepted_at between now()-interval '5 minutes' and now()+interval '1 minute'
 and p.receipt->'provider_status'='200'::jsonb and p.receipt->>'external_order_id'=new.provider_order_id
 and p.receipt->'is_test'='true'::jsonb and p.receipt->'test'='true'::jsonb
 and p.receipt->'provider_sandbox'='true'::jsonb and p.receipt->>'environment'='sandbox';
 if not found then return new;end if;
 insert into public.print_jobs(store_id,order_id,sector,printer,width,copy_no,receipt,receipt_text,request_id)
 select o.store_id,o.id,s.sector,s.printer,s.width,n,
 o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'),
 public.dg_receipt_text(o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'))
 || 'Setor: '||public.dg_clean_text(s.sector)||' Via: '||n::text||chr(10),
 '00000000-0000-0000-0000-000000000000'::uuid
 from public.print_sectors s cross join lateral generate_series(1,s.copies) n
 where s.store_id=o.store_id and s.enabled and (cardinality(s.sources)=0 or '99food'=any(s.sources))
 and not exists(select 1 from public.print_jobs j where j.order_id=o.id and j.sector=s.sector and j.copy_no=n)
 on conflict do nothing;
 return new;
end $print$;
revoke all on function pitacco_private.food99_enqueue_confirmed_print() from public,anon,authenticated,service_role;
drop trigger if exists food99_enqueue_confirmed_print on pitacco_private.food99_action_journal;
create trigger food99_enqueue_confirmed_print after update of state on pitacco_private.food99_action_journal
 for each row execute function pitacco_private.food99_enqueue_confirmed_print();
commit;
