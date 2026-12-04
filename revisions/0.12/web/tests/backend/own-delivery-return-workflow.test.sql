-- Disposable database only: pure inspection and permission assertions.
begin;
do $test$ declare items jsonb:='[{"line":1,"name":"Fixture","quantity":2}]';
begin
 assert pitacco_private.own_return_inspection(items,'[{"line":1,"eligible":0,"quarantine":1,"damaged":1,"missing":0,"safety_checked":false}]');
 assert not pitacco_private.own_return_inspection(items,'[{"line":1,"eligible":0,"quarantine":2,"damaged":0,"missing":0,"safety_checked":false}]');
 begin perform pitacco_private.own_return_inspection(items,'[{"line":1,"eligible":2,"quarantine":0,"damaged":0,"missing":0,"safety_checked":false}]');raise exception 'TEST FAILURE unsafe restock';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.own_return_inspection(items,'[{"line":1,"eligible":0,"quarantine":1,"damaged":0,"missing":0}]');raise exception 'TEST FAILURE incomplete count';exception when invalid_parameter_value then null;end;
 assert not has_table_privilege('authenticated','pitacco_private.own_return_damage_decisions','insert');
 assert not has_table_privilege('authenticated','pitacco_private.own_delivery_returns','update');
 assert not has_function_privilege('anon','public.pitacco_own_return_damage_decide(uuid,text,bigint,bigint,text,boolean,boolean,text,text)','execute');
end $test$;
rollback;
