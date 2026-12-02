begin;
do $test$
declare owner_id uuid:=gen_random_uuid(); other_id uuid:=gen_random_uuid(); previous jsonb:=jsonb_build_object('api_key',repeat('A',40),'webhook_token',repeat('W',40)); next_key jsonb:=jsonb_build_object('api_key',repeat('B',40),'webhook_token',repeat('W',40)); staged jsonb; result jsonb; revision uuid;
begin
 insert into auth.users(id,email,email_confirmed_at) values(owner_id,owner_id::text||'@example.invalid',now()),(other_id,other_id::text||'@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(owner_id,sha256(convert_to(owner_id::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 assert not has_function_privilege('authenticated','public.pitacco_asaas_managed_runtime()','execute');
 assert not has_function_privilege('authenticated','public.pitacco_asaas_rotation_commit(uuid,text,uuid,uuid,jsonb)','execute');
 assert has_function_privilege('service_role','public.pitacco_asaas_rotation_commit(uuid,text,uuid,uuid,jsonb)','execute');
 assert public.pitacco_asaas_managed_runtime() is null;
 staged:=public.pitacco_provider_candidate_save('asaas_production',next_key);
 begin perform public.pitacco_asaas_rotation_commit(other_id,'activate',null,(staged->>'revision')::uuid,previous);raise exception 'TEST unauthorized';exception when insufficient_privilege then null;end;
 result:=public.pitacco_asaas_rotation_commit(owner_id,'activate',null,(staged->>'revision')::uuid,previous);
 revision:=(result->>'revision')::uuid;
 assert public.pitacco_asaas_managed_runtime()->'current'=next_key;
 assert public.pitacco_asaas_managed_runtime()->'previous'=previous;
 assert not (public.pitacco_asaas_rotation_status() ? 'current');
 begin perform public.pitacco_asaas_rotation_commit(owner_id,'rollback',null,null,null);raise exception 'TEST stale revision';exception when raise_exception then if sqlerrm='TEST stale revision' then raise;end if;end;
 staged:=public.pitacco_provider_candidate_save('asaas_production',next_key||jsonb_build_object('webhook_token',repeat('Z',40)));
 begin perform public.pitacco_asaas_rotation_commit(owner_id,'activate',revision,(staged->>'revision')::uuid,null);raise exception 'TEST changed webhook';exception when raise_exception then if sqlerrm='TEST changed webhook' then raise;end if;end;
 result:=public.pitacco_asaas_rotation_commit(owner_id,'rollback',revision,null,null);
 assert public.pitacco_asaas_managed_runtime()->'current'=previous;
 assert public.pitacco_asaas_managed_runtime()->'previous'=next_key;
 assert not exists(select 1 from pitacco_private.control_audit where actor=owner_id and (details::text like '%'||repeat('A',40)||'%' or details::text like '%'||repeat('B',40)||'%'));
 assert not has_function_privilege('authenticated','public.pitacco_ifood_candidate_scope(boolean)','execute');
end $test$;
rollback;
