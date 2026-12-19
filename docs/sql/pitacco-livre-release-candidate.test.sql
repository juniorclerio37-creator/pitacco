-- Disposable fixture only; contains no live shop or payment data.
begin;
do $test$
declare u uuid:=gen_random_uuid(); foreign_u uuid:=gen_random_uuid(); s uuid; s2 uuid; c uuid; flex uuid; inv uuid; inv2 uuid; req uuid; rev text; offer jsonb; v jsonb; old_flex jsonb; due timestamptz; signup_user uuid:=gen_random_uuid(); flex_user uuid:=gen_random_uuid(); signup record; signup_contract uuid; new_flex record; expired_store uuid; expired_contract uuid; new_contract uuid;
begin
 select x into old_flex from pitacco_private.plan_catalog_versions p cross join lateral jsonb_array_elements(p.plans)x where p.revision='2026-11-24-v4' and x->>'code'='free';
 v:=public.pitacco_public_plan_offer();
 rev:=v->>'terms_version';
 select x into offer from jsonb_array_elements(v->'plans')x where x->>'code'='free';
 assert offer=old_flex,'Flex unchanged';
 assert exists(select 1 from jsonb_array_elements(v->'plans')x where x->>'code'='complete' and x->>'pricing_model'='merchant_chosen' and x->>'minimum_monthly_cents'='2990');
 assert not has_function_privilege('anon','public.pitacco_register_livre_store(text,text,text,text,bigint)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.request_livre_plan_change(uuid,text,text,bigint)','execute');
 insert into auth.users(id,email) values(u,u::text||'@example.invalid'),(foreign_u,foreign_u::text||'@example.invalid');
 insert into public.stores(name) values('Fixture Livre migration') returning id into s;
 insert into public.stores(name) values('Fixture unrelated') returning id into s2;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor'),(s2,foreign_u,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by,valid_from_at)
 values(s,'2026-11-24-v4','free',current_date-7,old_flex,u,now()-interval '7 days') returning id into flex;
 perform set_config('request.jwt.claim.sub',u::text,true);
 begin perform public.pitacco_merchant_confirm_livre(s,'complete',rev,2989);raise exception 'TEST accepted below minimum';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_merchant_confirm_livre(s2,'complete',rev,3990);raise exception 'TEST unauthorized';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_merchant_confirm_plan_change(s,'complete',rev);raise exception 'TEST old endpoint activated Livre';exception when others then if sqlerrm like 'TEST %' then raise;end if;end;
 req:=public.pitacco_merchant_confirm_livre(s,'complete',rev,3990);
 assert req=public.pitacco_merchant_confirm_livre(s,'complete',rev,3990);
 select contract_id into c from pitacco_private.fixo_prepaid_state where request_id=req;
 select id into inv from pitacco_private.commercial_invoices where contract_id=c;
 assert (select amount_cents=3990 from pitacco_private.commercial_invoices where id=inv);
 assert (select valid_until_at is null from pitacco_private.commercial_contracts where id=flex);
 assert public.pitacco_merchant_plan_options(s)->>'terms_version'=rev;
 begin insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,5990,'TEST-'||gen_random_uuid(),u,'Pagamento errado');raise exception 'TEST wrong amount accepted';exception when others then if sqlerrm like 'TEST %' then raise;end if;end;
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,3990,'TEST-'||gen_random_uuid(),u,'Confirmação sintética');
 assert (select status='approved' from pitacco_private.plan_change_requests where id=req);
 assert (select monthly_amount=39.90 from public.subscriptions where store_id=s);
 assert (select valid_until_at is not null from pitacco_private.commercial_contracts where id=flex);
 v:=public.pitacco_set_livre_monthly_amount(s,c,8745,inv);
 assert v->>'monthly_cents'='8745';
 assert (select amount_cents=3990 from pitacco_private.commercial_invoices where id=inv),'Issued invoice immutable';
 assert public.pitacco_merchant_plan_options(s)#>>'{livre_billing,pending_monthly_cents}'='8745';
 -- Verify the price lookup at the next originally scheduled period, independent
 -- from the wall clock used by the prepaid invoice worker.
 select (paid_until at time zone 'America/Sao_Paulo')::date into due from pitacco_private.fixo_prepaid_state where contract_id=c;
 assert pitacco_private.livre_invoice_cents(c,(v->>'effective_on')::date,3990)=8745;
 begin perform public.pitacco_set_livre_monthly_amount(s,c,4990,null);raise exception 'TEST accepted stale invoice revision';exception when serialization_failure then null;end;

 insert into auth.users(id,email) values(signup_user,signup_user::text||'@example.invalid'),(flex_user,flex_user::text||'@example.invalid');
 perform set_config('request.jwt.claim.sub',signup_user::text,true);
 begin perform public.pitacco_register_livre_store('Fixture Novo Livre','12345678901','complete',rev,2989);raise exception 'TEST signup below minimum';exception when invalid_parameter_value then null;end;
 select * into signup from public.pitacco_register_livre_store('Fixture Novo Livre','12345678901','complete',rev,2990);
 assert signup.trial_ends_at=now()+interval '15 days';
 select id into signup_contract from pitacco_private.commercial_contracts where store_id=signup.store_id and plan_code='complete';
 assert (select terms->>'monthly_cents'='2990' from pitacco_private.commercial_contracts where id=signup_contract);
 assert (select monthly_amount=29.90 from public.subscriptions where store_id=signup.store_id);
 assert pitacco_private.ensure_fixo_prepaid_invoice(signup_contract) is null;
 perform set_config('request.jwt.claim.sub',flex_user::text,true);
 select * into new_flex from public.pitacco_register_store_plan('Fixture Novo Flex','12345678902','free',rev);
 assert new_flex.trial_ends_at is null;
 assert (select terms=old_flex from pitacco_private.commercial_contracts where store_id=new_flex.store_id);

 -- Already-expired historical activation (the expiration engine is not part of
 -- this candidate). Reselecting must not grant a second trial.
 perform set_config('request.jwt.claim.sub',u::text,true);
 insert into public.stores(name) values('Fixture previous expired') returning id into expired_store;
 insert into public.store_members(store_id,user_id,role) values(expired_store,u,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by,valid_until_at)
 values(expired_store,'2026-11-24-v4','complete',current_date-10,jsonb_build_object('monthly_cents',5990),u,now()-interval '1 day') returning id into expired_contract;
 insert into pitacco_private.fixo_activation_expirations(contract_id,store_id) values(expired_contract,expired_store);
 new_contract:=public.pitacco_confirm_livre_reselection(expired_store,expired_contract,'complete',rev,'Nova contratação de teste',4990);
 assert (select terms->>'monthly_cents'='4990' and terms->>'trial_days'='0' from pitacco_private.commercial_contracts where id=new_contract);
 assert (select amount_cents=4990 from pitacco_private.commercial_invoices where contract_id=new_contract);
 assert (select valid_until_at is not null from pitacco_private.commercial_contracts where id=expired_contract);
end $test$;
rollback;
