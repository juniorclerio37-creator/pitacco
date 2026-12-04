-- Isolated DB after workflow and finance scripts. Full transaction tests
-- with real schema/fixtures are mandatory before production.
begin;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.own_return_balance_entries','insert');
 assert not has_table_privilege('authenticated','pitacco_private.own_return_balance_entries','update');
 assert not has_function_privilege('anon','public.pitacco_own_return_post_damage(uuid)','execute');
 assert not has_function_privilege('anon','public.pitacco_own_return_reverse_damage(uuid,text)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.own_return_net_debit(uuid,uuid,date,date)','execute');
end $test$;
rollback;
