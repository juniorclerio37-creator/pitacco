-- Run only in an isolated database after the candidate.
begin;
do $test$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; inv uuid; rev text; offer jsonb; amount bigint;
begin
 assert pitacco_private.livre_monthly_cents(2990)=2990;
 assert pitacco_private.livre_monthly_cents(3990)=3990;
 assert pitacco_private.livre_monthly_cents(15000)=15000;
 begin perform pitacco_private.livre_monthly_cents(2989); raise exception 'accepted below minimum'; exception when invalid_parameter_value then null; end;
 begin perform pitacco_private.livre_monthly_cents(2990.5); raise exception 'accepted fractional cents'; exception when invalid_parameter_value then null; end;
 begin perform pitacco_private.livre_monthly_cents(null); raise exception 'accepted null'; exception when invalid_parameter_value then null; end;
 assert not has_function_privilege('authenticated','pitacco_private.livre_monthly_cents(numeric)','execute');
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 insert into public.stores(name) values('Fixture Livre') returning id into s;
 select revision into rev from public.pitacco_plan_catalog_signal where singleton;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=rev and x->>'code'='complete';
 offer:=offer||jsonb_build_object('monthly_cents',3990);
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 values(s,rev,'complete',(now() at time zone 'America/Sao_Paulo')::date,offer,u) returning id into c;
 insert into pitacco_private.fixo_prepaid_state(contract_id,first_due_at) values(c,now());
 inv:=pitacco_private.ensure_fixo_prepaid_invoice(c);
 assert inv is not null;
 select amount_cents into amount from pitacco_private.commercial_invoices where id=inv;
 assert amount=3990;
 assert inv=pitacco_private.ensure_fixo_prepaid_invoice(c);
 begin
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,5990,'TEST-'||gen_random_uuid(),u,'Pagamento de valor incorreto');
 raise exception 'Accepted incorrect settlement';
 exception when others then if sqlerrm='Accepted incorrect settlement' then raise;end if;end;
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,3990,'TEST-'||gen_random_uuid(),u,'Pagamento sintético confirmado');
 assert (select monthly_amount=39.90 from public.subscriptions where store_id=s);
 assert (select paid_until>now() from pitacco_private.fixo_prepaid_state where contract_id=c);
end $test$;
rollback;
