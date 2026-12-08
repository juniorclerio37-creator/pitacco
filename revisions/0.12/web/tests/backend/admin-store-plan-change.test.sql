begin;
do $test$
declare owner_id uuid:=gen_random_uuid(); mgr uuid:=gen_random_uuid(); s uuid; t uuid; v uuid; fixed uuid; flex uuid; inv uuid; rev text; req uuid;
begin
 insert into auth.users(id,email,email_confirmed_at) values(owner_id,owner_id::text||'@example.invalid',now()),(mgr,mgr::text||'@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(owner_id,sha256(convert_to(owner_id::text,'UTF8')));
 insert into public.stores(name) values('Admin plan fixture') returning id into s;
 insert into public.stores(name) values('Expired plan fixture') returning id into t;
 insert into public.stores(name) values('Asaas reservation fixture') returning id into v;
 insert into public.store_members(store_id,user_id,role) values(s,mgr,'gestor'),(t,mgr,'gestor'),(v,mgr,'gestor');
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 rev:=public.pitacco_owner_plan_catalog()->>'terms_version';
 fixed:=public.pitacco_owner_change_store_plan(s,'complete',rev,'Admin requested Fixo');
 assert (select activated_at is null and not first_trial_grace from pitacco_private.fixo_prepaid_state where contract_id=fixed);
 flex:=public.pitacco_owner_change_store_plan(s,'free',rev,'Admin requested Flex');
 assert (select plan_code='free' from pitacco_private.commercial_contracts where id=flex);
 assert (select valid_until_at is not null from pitacco_private.commercial_contracts where id=fixed);
 assert pitacco_private.commercial_plan_access(s)='ready';
 assert not exists(select 1 from pitacco_private.subscription_admin_controls where store_id=s and courtesy_until is not null);
 assert not exists(select 1 from pitacco_private.commercial_manual_payments p join pitacco_private.commercial_invoices i on i.id=p.invoice_id where i.contract_id=fixed);
 fixed:=public.pitacco_owner_change_store_plan(t,'complete',rev,'Expired plan fixture');
 perform set_config('request.jwt.claim.sub',mgr::text,true);
 begin perform public.pitacco_owner_change_store_plan(v,'free',rev,'Unauthorized attempt');raise exception 'expected authorization rejection';exception when insufficient_privilege then null;end;
 assert not public.pitacco_merchant_expire_unpaid_fixo(t);
 update pitacco_private.fixo_prepaid_state set first_due_at=now()-interval '48 hours' where contract_id=fixed;
 assert public.pitacco_merchant_expire_unpaid_fixo(t);
 assert not public.pitacco_merchant_expire_unpaid_fixo(t);
 req:=public.pitacco_merchant_confirm_plan_change(t,'complete',rev);
 assert (select not first_trial_grace and activated_at is null from pitacco_private.fixo_prepaid_state where request_id=req);
 assert not exists(select 1 from pitacco_private.subscription_admin_controls where store_id=t and courtesy_until is not null);
 -- Same-day rehire must leave the original contract untouched.
 assert (select count(*)=2 from pitacco_private.commercial_contracts where store_id=t and plan_code='complete');
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 fixed:=public.pitacco_owner_change_store_plan(v,'complete',rev,'Provider guard fixture');
 select id into inv from pitacco_private.commercial_invoices where contract_id=fixed;
 insert into pitacco_private.asaas_commercial_customers(store_id,customer_id) values(v,'cus_fixture_plan_guard');
 insert into pitacco_private.asaas_commercial_charges(invoice_id,customer_id) values(inv,'cus_fixture_plan_guard');
 begin perform public.pitacco_owner_change_store_plan(v,'free',rev,'Do not bypass reserved charge');raise exception 'TEST provider guard failed';exception when raise_exception then if sqlerrm like 'TEST %' then raise;end if;end;
 assert (select valid_until_at is null from pitacco_private.commercial_contracts where id=fixed);
 assert not has_function_privilege('anon','public.pitacco_owner_change_store_plan(uuid,text,text,text)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.cancel_unpaid_fixo_local(uuid,uuid,text,boolean)','EXECUTE');
end $test$;
rollback;

begin;
do $renewal$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; first_inv uuid; next_inv uuid; rev text; cutoff timestamptz; f uuid;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,u::text||'@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to(u::text,'UTF8')));
 insert into public.stores(name) values('Renewal expiration fixture') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 perform set_config('request.jwt.claim.sub',u::text,true);
 rev:=public.pitacco_owner_plan_catalog()->>'terms_version';
 c:=public.pitacco_owner_change_store_plan(s,'complete',rev,'Renewal fixture');
 select id into first_inv from pitacco_private.commercial_invoices where contract_id=c;
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(first_inv,5990,'TEST-'||gen_random_uuid(),u,'Confirmed fixture');
 -- The simulated prior period is genuinely paid; the new period has no payment.
 cutoff:=now()-interval '49 hours';
 update pitacco_private.fixo_prepaid_state set activated_at=cutoff-interval '1 month',paid_until=cutoff where contract_id=c;
 -- Set a distinct historical billing period before issuing the renewal.
 update pitacco_private.commercial_closings set due_at=cutoff-interval '1 month' where contract_id=c;
 update pitacco_private.commercial_invoices set due_at=cutoff-interval '1 month' where id=first_inv;
 next_inv:=pitacco_private.ensure_fixo_prepaid_invoice(c);
 assert next_inv is not null and next_inv<>first_inv;
 assert pitacco_private.expire_local_fixo_batch()>=1;
 assert (select state='calculated' from pitacco_private.commercial_closings b join pitacco_private.commercial_invoices i using(contract_id,kind,period_end) where i.id=first_inv);
 assert (select b.details->>'cancelled_unpaid_fixo'='true' from pitacco_private.commercial_closings b join pitacco_private.commercial_invoices i using(contract_id,kind,period_end) where i.id=next_inv);
 assert exists(select 1 from pitacco_private.commercial_manual_payments where invoice_id=first_inv);
 assert not exists(select 1 from pitacco_private.commercial_manual_payments where invoice_id=next_inv);
 f:=public.pitacco_owner_change_store_plan(s,'free',rev,'Change after renewal expired');
 assert (select plan_code='free' from pitacco_private.commercial_contracts where id=f);
end $renewal$;
rollback;
