-- Hide accounting-only 99Food recoveries at the operational RPC boundary.
-- Preserve the installed function, permissions, and all financial records.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $patch$
DECLARE
  old_def text := pg_get_functiondef('public.pitacco_daily_operational_orders(uuid)'::regprocedure);
  anchor text := 'and o.store_id=p_store and o.status in';
  guard text := $guard$
 and not coalesce((
  o.source = '99food' and o.status = 'accepted'
  and o.preparation_status = 'completed'
  and o.receipt->>'environment' = 'production'
  and o.receipt->>'provider_status' = '600'
  and o.receipt->>'provider_historical_recovery' = 'true'
  and o.receipt->>'is_test' = 'false'
  and o.receipt->>'test' = 'false'
  and o.receipt->>'provider_sandbox' = 'false'
 ), false) /* pitacco_financial_recovery_board_guard */
$guard$;
BEGIN
  IF position('pitacco_financial_recovery_board_guard' in old_def) = 0 THEN
    IF array_length(string_to_array(old_def, anchor), 1) IS DISTINCT FROM 2 THEN
      RAISE EXCEPTION 'Unexpected operational RPC definition; no changes applied';
    END IF;
    EXECUTE replace(old_def, anchor, guard || E'\n ' || anchor);
  END IF;
  IF position('pitacco_financial_recovery_board_guard' in pg_get_functiondef('public.pitacco_daily_operational_orders(uuid)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'Operational guard not installed';
  END IF;
END
$patch$;
NOTIFY pgrst, 'reload schema';
COMMIT;
