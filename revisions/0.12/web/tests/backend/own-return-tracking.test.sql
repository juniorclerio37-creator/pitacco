-- Run only in a disposable DB after staged dependencies.
begin;
do $test$ begin
 assert not has_function_privilege('anon','pitacco_private.track_public_order_before_return(uuid)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.track_public_order_before_return(uuid)','execute');
 assert has_function_privilege('anon','public.pitacco_track_public_order(uuid)','execute');
 assert public.pitacco_track_public_order(null) is null;
 assert public.pitacco_track_public_order('00000000-0000-0000-0000-000000000000'::uuid) is null;
end $test$;
rollback;
