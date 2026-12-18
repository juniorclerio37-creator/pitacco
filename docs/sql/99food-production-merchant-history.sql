-- Read-only classification: restore verified 99Food production terminal orders
-- to merchant history. Does not change any order, delivery, finance or board.
BEGIN;
SET LOCAL lock_timeout='3s';
DO $patch$
DECLARE
 f text;
 sig regprocedure:='public.pitacco_merchant_order_history(uuid,date,date,text,text,text,integer)'::regprocedure;
 original_acl aclitem[];
 needle text:=$needle$when o.preparation_status='completed' then case when o.source='proprio' and o.receipt->>'logistics'='retirada' then 'completed' else 'ready' end$needle$;
 branch text:=$branch$when d.id is null and o.source='99food' and o.status='accepted' and o.preparation_status='completed'
 and o.receipt->>'environment'='production' and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and o.receipt->'provider_status'='600'::jsonb
 and (
  (o.receipt->>'logistics'='marketplace' and nullif(o.receipt->>'provider_native_completion_confirmed_at','') is not null)
  or (o.receipt->>'source'='99food' and o.receipt->'provider_historical_recovery'='true'::jsonb
      and o.receipt->>'logistics' in ('loja','marketplace'))
 ) then 'completed'$branch$;
BEGIN
 SELECT proacl INTO original_acl FROM pg_proc WHERE oid=sig AND NOT prosecdef;
 IF NOT FOUND THEN RAISE EXCEPTION 'Unexpected history security mode'; END IF;
 f:=pg_get_functiondef(sig);
 IF strpos(f,'auth.uid() is not null and public.is_store_manager(p_store) and o.store_id=p_store')=0
 OR strpos(f,'where r.stage in (''completed'',''cancelled'',''rejected'')')=0
 OR strpos(f,'offset p_offset limit 51')=0
 THEN RAISE EXCEPTION 'Unexpected merchant history authorization or pagination'; END IF;
 IF strpos(f,branch)>0 THEN RETURN; END IF;
 IF strpos(f,needle)=0 OR strpos(replace(f,needle,''),needle)>0
 THEN RAISE EXCEPTION 'Unexpected merchant history definition'; END IF;
 EXECUTE replace(f,needle,branch||E'\n '||needle);
 IF NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=sig AND NOT prosecdef AND proacl IS NOT DISTINCT FROM original_acl)
 THEN RAISE EXCEPTION 'History privileges changed'; END IF;
END $patch$;
NOTIFY pgrst,'reload schema';
COMMIT;
