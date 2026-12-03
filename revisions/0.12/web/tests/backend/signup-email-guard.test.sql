begin;
insert into auth.users(id,email,email_confirmed_at) values ('f1000000-0000-0000-0000-000000000001','linked-fixture@example.invalid',now()),('f1000000-0000-0000-0000-000000000002','fresh-fixture@example.invalid',now());
insert into public.stores(id,name) values ('f2000000-0000-0000-0000-000000000001','Existing merchant');
insert into public.store_members(store_id,user_id,role) values ('f2000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','f1000000-0000-0000-0000-000000000001',true);
do $$begin
 assert public.pitacco_signup_account_state()->>'state'='linked';
 begin
  perform public.pitacco_register_store_plan('Outra loja','52998224725','free','2026-11-24-v4');
  raise exception 'Duplicate registration was allowed';
 exception when raise_exception then
  if sqlerrm not like 'Este e-mail já está vinculado%' then raise;end if;
 end;
 assert not has_function_privilege('anon','public.pitacco_signup_account_state()','execute');
end$$;
select set_config('request.jwt.claim.sub','f1000000-0000-0000-0000-000000000002',true);
do $$begin assert public.pitacco_signup_account_state()->>'state'='available';end$$;
reset role;
do $check$ begin assert (select count(*) from public.stores where name='Outra loja')=0;end $check$;
rollback;
