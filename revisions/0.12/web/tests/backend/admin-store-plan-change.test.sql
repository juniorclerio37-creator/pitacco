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

-- Provider deletion requires a matching, unexpired lease and a single durable
-- attempt; historical payments are not changed and ambiguous provider data
-- cannot release a store to contract a new plan.
begin;
do $external$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; inv uuid; rev text; j jsonb; lease_id uuid; outcome text;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,u::text||'@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to(u::text,'UTF8')));
 insert into public.stores(name) values('External Fixo expiry fixture') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 perform set_config('request.jwt.claim.sub',u::text,true);
 update pitacco_private.subscription_control set asaas_environment='production';
 rev:=public.pitacco_owner_plan_catalog()->>'terms_version';
 c:=public.pitacco_owner_change_store_plan(s,'complete',rev,'External fixture');
 select id into inv from pitacco_private.commercial_invoices where contract_id=c;
 update pitacco_private.fixo_prepaid_state set first_due_at=now()-interval '49 hours' where contract_id=c;
 update pitacco_private.commercial_invoices set due_at=now()-interval '49 hours' where id=inv;
 assert pitacco_private.fixo_invoice_after_deadline(inv);
 insert into pitacco_private.asaas_commercial_customers(store_id,customer_id) values(s,'cus_external_expiry_fixture');
 insert into pitacco_private.asaas_commercial_charges(invoice_id,customer_id,payment_id,created_at) values(inv,'cus_external_expiry_fixture','pay_external_expiry_fixture',now()-interval '1 hour');
 assert not public.pitacco_merchant_expire_unpaid_fixo(s);
 assert pitacco_private.fixo_external_expiry_eligible(inv);
 j:=public.pitacco_asaas_claim_fixo_expiry();
 assert j->>'invoice_id'=inv::text;
 lease_id:=(j->>'lease')::uuid;
 assert public.pitacco_asaas_claim_fixo_expiry() is null;
 assert not public.pitacco_asaas_start_fixo_delete(inv,gen_random_uuid(),'pay_external_expiry_fixture','cus_external_expiry_fixture');
 assert not public.pitacco_asaas_start_fixo_delete(inv,lease_id,'pay_other','cus_external_expiry_fixture');
 assert public.pitacco_asaas_start_fixo_delete(inv,lease_id,'pay_external_expiry_fixture','cus_external_expiry_fixture');
 assert not public.pitacco_asaas_start_fixo_delete(inv,lease_id,'pay_external_expiry_fixture','cus_external_expiry_fixture');
 assert public.pitacco_asaas_finish_fixo_expiry(inv,lease_id,'uncertain','pay_external_expiry_fixture','cus_external_expiry_fixture')='uncertain';
 assert not public.pitacco_merchant_expire_unpaid_fixo(s);
 update pitacco_private.fixo_asaas_expiry_jobs set next_at=now() where invoice_id=inv;
 j:=public.pitacco_asaas_claim_fixo_expiry();
 assert (j->>'delete_attempted')::boolean;
 lease_id:=(j->>'lease')::uuid;
 assert public.pitacco_asaas_record_commercial_incident(inv,'pay_external_expiry_fixture','cus_external_expiry_fixture','PAYMENT_DELETED','OVERDUE')='review_required';
 outcome:=public.pitacco_asaas_finish_fixo_expiry(inv,lease_id,'deleted','pay_external_expiry_fixture','cus_external_expiry_fixture');
 assert outcome='deleted',outcome;
 assert (select valid_until_at is not null from pitacco_private.commercial_contracts where id=c);
 assert not exists(select 1 from pitacco_private.commercial_manual_payments where invoice_id=inv);
 assert public.pitacco_commercial_invoices(s,0)#>>'{rows,0,status}'='cancelled';
 assert pitacco_private.commercial_plan_access(s)='selection_required';
 perform public.pitacco_merchant_confirm_plan_change(s,'free',rev);
 assert pitacco_private.commercial_plan_access(s)='ready';
 assert not exists(select 1 from pitacco_private.subscription_admin_controls where store_id=s and courtesy_until is not null);
 assert not has_function_privilege('authenticated','public.pitacco_asaas_claim_fixo_expiry()','execute');
 assert not has_function_privilege('authenticated','public.pitacco_asaas_finish_fixo_expiry(uuid,uuid,text,text,text)','execute');
end $external$;
rollback;
