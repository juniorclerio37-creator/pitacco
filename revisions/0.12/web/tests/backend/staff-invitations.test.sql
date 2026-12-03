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
 j:=public.pitacco_save_staff_access_proposal(s,'invite-worker@example.invalid','Funcionário',array['orders.view','orders.prepare'],0);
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
