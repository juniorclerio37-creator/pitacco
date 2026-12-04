begin;
do $test$ begin
 assert not has_function_privilege('authenticated','pitacco_private.own_return_beverage_limit(uuid,uuid,uuid)','execute');
 assert not has_function_privilege('anon','public.pitacco_own_return_recover_beverage(uuid,uuid,integer,boolean)','execute');
 assert not has_function_privilege('anon','public.pitacco_own_return_beverages(uuid)','execute');
 assert pitacco_private.own_return_beverage_limit('00000000-0000-0000-0000-000000000000','00000000-0000-0000-0000-000000000000','00000000-0000-0000-0000-000000000000')=0;
 assert strpos(pg_get_functiondef('public.pitacco_confirm_sealed_beverage_return(uuid,uuid,uuid,integer,uuid,boolean,boolean)'::regprocedure),'pitacco_private.own_return_beverage_limit(')>0;
end $test$;
rollback;
