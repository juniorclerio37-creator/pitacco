begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f5100000-0000-0000-0000-000000000001','invite-manager@example.invalid',now()),
 ('f5100000-0000-0000-0000-000000000002','invite-worker@example.invalid',now()),
 ('f5100000-0000-0000-0000-000000000003','invite-wrong@example.invalid',now()),
 ('f5100000-0000-0000-0000-000000000004','invite-unverified@example.invalid',null);
insert into public.stores(id,name) values ('f5200000-0000-0000-0000-000000000001','Invitation fixture');
insert into public.store_members(store_id,user_id,role) values ('f5200000-0000-0000-0000-000000000001','f5100000-0000-0000-0000-000000000001','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f5200000-0000-0000-0000-000000000001'; j jsonb; p uuid; old_code text; new_code text; unverified_code text;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'invite-worker@example.invalid','Funcionário',array['orders.create'],0);
 p:=(j->>'id')::uuid;
 old_code:=public.pitacco_issue_staff_invite(s,p,1)->>'code';
 new_code:=public.pitacco_issue_staff_invite(s,p,1)->>'code';
 assert old_code<>new_code and length(new_code)=48;
 assert exists(select 1 from jsonb_array_elements(public.pitacco_staff_invite_status(s)) v where v->>'proposal_id'=p::text and v->>'state'='invited' and not(v?'code') and not(v?'token_hash'));
 perform set_config('test.staff_invite_code',new_code,true);
 perform set_config('test.staff_old_code',old_code,true);
 perform set_config('test.staff_proposal',p::text,true);
 j:=public.pitacco_save_staff_access_proposal(s,'invite-unverified@example.invalid','Não confirmado',array['orders.view'],0);
 unverified_code:=public.pitacco_issue_staff_invite(s,(j->>'id')::uuid,1)->>'code';
 perform set_config('test.staff_unverified_code',unverified_code,true);
end $test$;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000003',true);
do $test$ begin
 begin
  perform public.pitacco_claim_staff_invite(current_setting('test.staff_invite_code'));
  raise exception 'wrong email accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000004',true);
do $test$ begin
 begin
  perform public.pitacco_claim_staff_invite(current_setting('test.staff_unverified_code'));
  raise exception 'unverified email accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000002',true);
do $test$
declare s uuid:='f5200000-0000-0000-0000-000000000001'; code text:=current_setting('test.staff_invite_code');
begin
 begin
  perform public.pitacco_claim_staff_invite(current_setting('test.staff_old_code'));
  raise exception 'replaced code accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 assert public.pitacco_claim_staff_invite(code)->>'status'='claimed';
 assert public.pitacco_staff_session_route()->>'mode'='staff';
 assert public.pitacco_staff_session_route()->'workspaces'->0->'permissions'='["orders.create"]'::jsonb;
 assert not public.can_access_store(s);
 begin
  perform public.pitacco_claim_staff_invite(code);
  raise exception 'replayed code accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f5200000-0000-0000-0000-000000000001'; p uuid:=current_setting('test.staff_proposal')::uuid;
begin
 assert exists(select 1 from jsonb_array_elements(public.pitacco_staff_invite_status(s)) v where v->>'proposal_id'=p::text and v->>'state'='bound');
 perform public.pitacco_revoke_staff_access(s,p,1);
 assert exists(select 1 from jsonb_array_elements(public.pitacco_staff_invite_status(s)) v where v->>'proposal_id'=p::text and v->>'state'='pending');
 perform set_config('test.staff_cancel_code',public.pitacco_issue_staff_invite(s,p,1)->>'code',true);
 perform public.pitacco_cancel_staff_invite(s,p,1);
 perform set_config('test.staff_changed_code',public.pitacco_issue_staff_invite(s,p,1)->>'code',true);
 perform public.pitacco_save_staff_access_proposal(s,'invite-worker@example.invalid','Funcionário',array['orders.view'],1);
end $test$;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000002',true);
do $test$ begin
 assert public.pitacco_staff_session_route()=jsonb_build_object('mode','staff','workspaces','[]'::jsonb);
 begin
  perform public.pitacco_claim_staff_invite(current_setting('test.staff_cancel_code'));
  raise exception 'cancelled invitation accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_claim_staff_invite(current_setting('test.staff_changed_code'));
  raise exception 'stale revision accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.staff_invitations','SELECT');
 assert not has_function_privilege('anon','public.pitacco_claim_staff_invite(text)','EXECUTE');
 assert not exists(select 1 from public.store_members where user_id='f5100000-0000-0000-0000-000000000002');
end $test$;
rollback;

-- A confirmed account is not enough: the specific session must be live, and
-- neither a courier nor platform owner identity may overlap with staff.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a4100000-0000-0000-0000-000000000001','identity-manager@example.invalid',now()),
 ('a4100000-0000-0000-0000-000000000002','identity-worker@example.invalid',now()),
 ('a4100000-0000-0000-0000-000000000003','identity-courier@example.invalid',now()),
 ('a4100000-0000-0000-0000-000000000004','identity-platform@example.invalid',now());
insert into public.stores(id,name) values ('a4200000-0000-0000-0000-000000000001','Identity A');
insert into public.store_members(store_id,user_id,role) values ('a4200000-0000-0000-0000-000000000001','a4100000-0000-0000-0000-000000000001','gestor');
insert into public.couriers(id,user_id,store_id,name,fleet_type,active,available) values
 ('a4300000-0000-0000-0000-000000000001','a4100000-0000-0000-0000-000000000003','a4200000-0000-0000-0000-000000000001','Courier','propria',true,true);
insert into pitacco_private.platform_owner(user_id,login_name_hash) values ('a4100000-0000-0000-0000-000000000004',sha256(convert_to('12345678901','UTF8')));
set local role authenticated;
select set_config('request.jwt.claim.sub','a4100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a4200000-0000-0000-0000-000000000001'; j jsonb; e text;
begin
 foreach e in array array['identity-courier@example.invalid','identity-platform@example.invalid'] loop
  j:=public.pitacco_save_staff_access_proposal(s,e,'Other role',array['orders.view'],0);
  begin
   perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
   raise exception 'TEST overlapping role' using errcode='P0002';
  exception when raise_exception then if sqlerrm not like 'É necessária uma conta individual%' then raise;end if;end;
 end loop;
 j:=public.pitacco_save_staff_access_proposal(s,'identity-worker@example.invalid','Staff',array['orders.view'],0);
 perform set_config('test.identity.proposal',j->>'id',true);
 perform set_config('test.identity.code',public.pitacco_issue_staff_invite(s,(j->>'id')::uuid,1)->>'code',true);
end $test$;
reset role;
update auth.sessions set not_after=now()-interval '1 minute' where user_id='a4100000-0000-0000-0000-000000000002';
set local role authenticated;
select set_config('request.jwt.claim.sub','a4100000-0000-0000-0000-000000000002',true);
do $test$ begin
 begin perform public.pitacco_claim_staff_invite(current_setting('test.identity.code'));
 raise exception 'expired session claimed' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update auth.sessions set not_after=now()+interval '1 hour' where user_id='a4100000-0000-0000-0000-000000000002';
set local role authenticated;
do $test$ begin
 assert public.pitacco_claim_staff_invite(current_setting('test.identity.code'))->>'status'='claimed';
 assert jsonb_array_length(public.pitacco_staff_workspaces())=1;
 perform set_config('request.jwt.claims','{"session_id":"a4100000-0000-0000-0000-000000000003"}',true);
 assert public.pitacco_staff_workspaces()='[]'::jsonb;
 perform set_config('request.jwt.claims','{}',true);
end $test$;
reset role;
update auth.sessions set not_after=now()-interval '1 minute' where user_id='a4100000-0000-0000-0000-000000000002';
set local role authenticated;
do $test$ begin
 assert public.pitacco_staff_session_route()=jsonb_build_object('mode','staff','workspaces','[]'::jsonb);
 begin perform public.pitacco_staff_kitchen_orders('a4200000-0000-0000-0000-000000000001');
 raise exception 'expired session read' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a4100000-0000-0000-0000-000000000001',true);
select public.pitacco_revoke_staff_access('a4200000-0000-0000-0000-000000000001',current_setting('test.identity.proposal')::uuid,1);
reset role;
do $test$ declare u uuid:='a4100000-0000-0000-0000-000000000002'; s uuid:='a4200000-0000-0000-0000-000000000001';
begin
 begin insert into public.couriers(user_id,store_id,name,fleet_type,active,available) values(u,s,'Forbidden','propria',true,true);
 raise exception 'revoked staff became courier' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to('12345678902','UTF8')));
 raise exception 'revoked staff became platform owner' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin update public.profiles set role='entregador' where id=u;
 raise exception 'revoked staff changed role' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert exists(select 1 from pitacco_private.staff_restricted_identities where user_id=u);
end $test$;
rollback;
