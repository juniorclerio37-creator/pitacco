-- Requires disposable migrated database; no production execution.
begin;
do $test$ begin
 assert not has_function_privilege('authenticated','pitacco_private.own_return_courier_busy(uuid)','execute');
 assert not has_function_privilege('anon','pitacco_private.own_return_close_attempt()','execute');
 assert not pitacco_private.own_return_courier_busy('00000000-0000-0000-0000-000000000000'::uuid);
 assert exists(select 1 from pg_trigger where tgrelid='public.deliveries'::regclass and tgname='own_return_assignment_guard' and not tgisinternal);
 assert exists(select 1 from pg_trigger where tgrelid='public.delivery_batches'::regclass and tgname='own_return_batch_guard' and not tgisinternal);
 assert exists(select 1 from pg_trigger where tgrelid='pitacco_private.own_delivery_returns'::regclass and tgname='own_return_close_attempt' and not tgisinternal);
 assert strpos(pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure),'pitacco_private.own_return_courier_busy(c)')>0;
end $test$;
rollback;
