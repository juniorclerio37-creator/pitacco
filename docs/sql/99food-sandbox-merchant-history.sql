-- Align the terminal merchant history with the shared web/Windows board.
-- Only a previously reconciled historical sandbox order with no local delivery.
-- No delivery, order, payment or permission mutation.
begin;
set local lock_timeout='3s';
do $patch$
declare f text; needle text:=$needle$when o.preparation_status='completed' then case when o.source='proprio' and o.receipt->>'logistics'='retirada' then 'completed' else 'ready' end$needle$;
 branch text:=$branch$when d.id is null and o.source='99food' and o.preparation_status='completed'
 and o.receipt->>'environment'='sandbox' and o.receipt->'provider_sandbox'='true'::jsonb
 and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->>'logistics'='loja' and o.receipt->'provider_status'='600'::jsonb
 and o.receipt->>'provider_completion_evidence'='legacy_sandbox_official_read'
 and nullif(o.receipt->>'provider_external_completion_observed_at','') is not null then 'completed'$branch$;
begin
 f:=pg_get_functiondef('public.pitacco_merchant_order_history(uuid,date,date,text,text,text,integer)'::regprocedure);
 if strpos(f,branch)>0 then return;end if;
 if strpos(f,needle)=0 or strpos(replace(f,needle,''),needle)>0 then raise exception 'Unexpected merchant history definition';end if;
 execute replace(f,needle,branch||E'\n '||needle);
end $patch$;
notify pgrst,'reload schema';
commit;
