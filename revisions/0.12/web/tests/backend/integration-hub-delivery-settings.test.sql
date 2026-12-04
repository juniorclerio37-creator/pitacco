begin;
insert into auth.users(id,email,email_confirmed_at) values ('fa100000-0000-0000-0000-000000000001','recovery-manager@example.invalid',now());
insert into public.stores(id,name) values ('fa200000-0000-0000-0000-000000000001','Recovery A'),('fa200000-0000-0000-0000-000000000002','Recovery B');
insert into public.store_members(store_id,user_id,role) values ('fa200000-0000-0000-0000-000000000001','fa100000-0000-0000-0000-000000000001','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','fa100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fa200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_merchant_delivery_recovery_policy(s);
 assert j->>'fallback_mode'='manual' and j->>'max_wait_minutes'='10' and j->>'revision'='0' and j->>'operational'='false';
 assert not (j ? 'sound_enabled');
 begin perform public.pitacco_merchant_delivery_recovery_save(s,0,10,'partner',null);raise exception 'missing ceiling accepted';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_merchant_delivery_recovery_save(s,0,15,'partner',1500);
 assert j->>'revision'='1' and j->>'max_fee_cents'='1500' and j->>'operational'='false';
 begin perform public.pitacco_merchant_delivery_recovery_save(s,0,5,'own',null);raise exception 'stale revision accepted';exception when serialization_failure then null;end;
 begin perform public.pitacco_merchant_delivery_recovery_policy('fa200000-0000-0000-0000-000000000002');raise exception 'cross store read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_merchant_delivery_recovery_save('fa200000-0000-0000-0000-000000000002',0,5,'manual',null);raise exception 'cross store write';exception when insufficient_privilege then null;end;
 assert public.pitacco_merchant_partner_delivery_cards(s,'{}'::uuid[])='[]'::jsonb;
 begin perform public.pitacco_merchant_partner_delivery_cards('fa200000-0000-0000-0000-000000000002','{}'::uuid[]);raise exception 'cross store cards';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_delivery_recovery_policy_audit where store_id='fa200000-0000-0000-0000-000000000001')=1;
 assert not has_table_privilege('authenticated','pitacco_private.integration_partner_order_card','select');
end $test$;
rollback;
