begin;
do $test$ declare j jsonb;
begin
 j:=pitacco_private.own_return_price_lines('{"subtotal":68,"items":[{"name":"Açaí","quantity":1,"unit_price":20,"modifiers":[{"price":2}],"unit_total":22},{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":3}],"unit_total":23}]}');
 assert j->0->>'unit_cents'='2200' and j->1->>'unit_cents'='2300';
 j:=pitacco_private.own_return_price_lines('{"subtotal":50,"items":[{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":2.50,"quantity":2}]}]}');
 assert j->0->>'unit_cents'='2500';
 j:=pitacco_private.own_return_price_lines('{"subtotal":40,"items":[{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":2.50}]}]}');
 assert j->0->>'unit_cents' is null;
 j:=pitacco_private.own_return_price_lines('{"items":[{"name":"Açaí","quantity":1,"unit_price":20,"modifiers":["Unknown"]}]}');
 assert j->0->>'unit_cents' is null;
 assert not has_function_privilege('anon','public.pitacco_own_return_confirm_compact(uuid,jsonb,text,boolean,boolean)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.own_return_line_details(uuid)','execute');
end $test$;
rollback;
