begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fa710000-0000-0000-0000-000000000001','mp-merchant-a@example.invalid',now()),
 ('fa710000-0000-0000-0000-000000000002','mp-merchant-b@example.invalid',now());
insert into auth.sessions(id,user_id) values
 ('fa710000-0000-0000-0000-000000000001','fa710000-0000-0000-0000-000000000001'),
 ('fa710000-0000-0000-0000-000000000002','fa710000-0000-0000-0000-000000000002') on conflict do nothing;
insert into public.stores(id,name) values
 ('fa720000-0000-0000-0000-000000000001','Commercial A'),
 ('fa720000-0000-0000-0000-000000000002','Commercial B');
insert into public.store_members(store_id,user_id,role) values
 ('fa720000-0000-0000-0000-000000000001','fa710000-0000-0000-0000-000000000001','gestor'),
 ('fa720000-0000-0000-0000-000000000002','fa710000-0000-0000-0000-000000000002','gestor');
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext)
 values('mercado-pago','production',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
update pitacco_private.integration_configuration_visibility set visible=true where provider='mercado-pago';
select set_config('request.jwt.claim.sub','fa710000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fa710000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_mp_production_oauth_authorize('fa720000-0000-0000-0000-000000000001');raise exception 'default release bypass';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.mp_commercial_oauth_release set enabled=true;
set local role authenticated;
do $test$ begin
 assert public.pitacco_mp_production_oauth_authorize('fa720000-0000-0000-0000-000000000001')->>'store_id'='fa720000-0000-0000-0000-000000000001';
 begin perform public.pitacco_mp_production_oauth_authorize('fa720000-0000-0000-0000-000000000002');raise exception 'cross store bypass';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='fa720000-0000-0000-0000-000000000001';a uuid:='fa710000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_mp_production_oauth_envelope(s,a,a)->>'revision'='1';
 j:=public.pitacco_mp_production_oauth_start(s,a,a,1,repeat('a',43),'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 perform public.pitacco_mp_production_oauth_consume(s,a,a,repeat('a',43));
 assert public.pitacco_mp_production_oauth_stage((j->>'claim')::uuid,s,a,a,'456','a***@example.invalid',now()+interval '10 days','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'pending_confirmation'='true';
 perform set_config('test.mp_commercial_claim_a',j->>'claim',true);
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='fa720000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_mp_production_oauth_confirm(s,current_setting('test.mp_commercial_claim_a')::uuid,'456',true);
 assert j->>'connected'='true' and j->>'payments_enabled'='false' and j->>'split_enabled'='false';
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'456',100,true,repeat('a',64));raise exception 'commercial enrollment enabled pilot charge';exception when insufficient_privilege then null;end;
end $test$;
reset role;
select set_config('request.jwt.claim.sub','fa710000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fa710000-0000-0000-0000-000000000002"}',true);
set local role service_role;
do $test$ declare s uuid:='fa720000-0000-0000-0000-000000000002';a uuid:='fa710000-0000-0000-0000-000000000002';j jsonb;begin
 j:=public.pitacco_mp_production_oauth_start(s,a,a,1,repeat('b',43),'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 perform public.pitacco_mp_production_oauth_consume(s,a,a,repeat('b',43));
 assert public.pitacco_mp_production_oauth_stage((j->>'claim')::uuid,s,a,a,'789','b***@example.invalid',now()+interval '10 days','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'pending_confirmation'='true';
 perform set_config('test.mp_commercial_claim_b',j->>'claim',true);
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 assert public.pitacco_mp_production_oauth_confirm('fa720000-0000-0000-0000-000000000002',current_setting('test.mp_commercial_claim_b')::uuid,'789',true)->>'connected'='true';
 begin perform public.pitacco_mp_production_oauth_status('fa720000-0000-0000-0000-000000000001');raise exception 'cross-store read';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.mp_production_oauth_connection where store_id in ('fa720000-0000-0000-0000-000000000001','fa720000-0000-0000-0000-000000000002'))=2;
 assert not exists(select 1 from pitacco_private.mp_production_pilot where store_id in ('fa720000-0000-0000-0000-000000000001','fa720000-0000-0000-0000-000000000002'));
 assert not has_table_privilege('authenticated','pitacco_private.integration_credential_vault','select');
 assert not has_table_privilege('authenticated','pitacco_private.mp_commercial_oauth_release','update');
end $test$;
rollback;
