-- Requires disposable migrated database; no production execution.
begin;
do $test$ begin
 assert to_regprocedure('pitacco_private.own_return_courier_busy(uuid)') is null;
 assert not exists(select 1 from pg_trigger where tgrelid='public.deliveries'::regclass and tgname='own_return_assignment_guard' and not tgisinternal);
 assert strpos(pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure),'pitacco_private.own_return_courier_busy(c)')=0;
 assert not has_function_privilege('authenticated','pitacco_private.own_return_release_stop()','execute');
 assert not has_function_privilege('anon','pitacco_private.own_return_close_attempt()','execute');
 assert exists(select 1 from pg_trigger where tgrelid='pitacco_private.own_delivery_returns'::regclass and tgname='own_return_release_stop' and not tgisinternal);
 assert exists(select 1 from pg_trigger where tgrelid='public.delivery_batches'::regclass and tgname='own_return_batch_guard' and not tgisinternal);
 assert exists(select 1 from pg_trigger where tgrelid='pitacco_private.own_delivery_returns'::regclass and tgname='own_return_close_attempt' and not tgisinternal);
end $test$;
rollback;
