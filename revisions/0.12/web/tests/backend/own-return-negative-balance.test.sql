-- Disposable DB; no live data. Verify installation and private ledger permissions.
begin;
do $test$ declare f text;
begin
 assert to_regprocedure('public.pitacco_own_return_account_balances(uuid)') is not null;
 assert not has_function_privilege('anon','public.pitacco_own_return_account_balances(uuid)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.own_return_account_balance(uuid,uuid)','execute');
 assert pitacco_private.own_return_account_balance('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002')=0;
 select pg_get_functiondef('public.pitacco_own_return_post_damage(uuid)'::regprocedure) into f;
 assert position('insufficient_unpaid_balance' in f)=0 and position('period_already_paid' in f)=0;
 assert position('pg_advisory_xact_lock' in f)>0;
 assert position('own_return_damage_withdrawals' in f)>0;
 select pg_get_functiondef('pitacco_private.own_return_guard_payout()'::regprocedure) into f;
 assert position('own_return_account_balance' in f)>0 and position('least(available' in f)>0;
end $test$;
rollback;
