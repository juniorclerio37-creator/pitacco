-- Host-only queue: approved invitations are checked without granting access
-- or activating any account. No URL, secret or token ever enters this queue.
BEGIN;
SET LOCAL lock_timeout='5s';
CREATE TABLE IF NOT EXISTS pitacco_private.marketplace_99food_enrollment_attempt_v2 (
 connection_id uuid PRIMARY KEY REFERENCES pitacco_private.marketplace_connections_v2(id),
 reviewed_at timestamptz NOT NULL,
 claim uuid NOT NULL,
 checked_at timestamptz NOT NULL,
 next_attempt_at timestamptz NOT NULL,
 result text NOT NULL CHECK(result IN ('checking','unconfirmed','prepared'))
);
ALTER TABLE pitacco_private.marketplace_99food_enrollment_attempt_v2 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.marketplace_99food_enrollment_attempt_v2 FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_enrollment_claim_v2()
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE x record; k uuid:=gen_random_uuid(); t timestamptz:=clock_timestamp();
BEGIN
 SELECT c.id,c.store_id,c.external_shop_id,r.reviewed_at INTO x
 FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_enrollment_attempt_v2 a ON a.connection_id=c.id
 WHERE c.provider='99food' AND c.environment='production' AND c.state='pending'
 AND c.external_shop_id<>'5764608224175853542'
 AND r.decision='awaiting' AND coalesce(r.expires_at,r.reviewed_at+interval '7 days')>t
 AND EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=r.reviewed_by)
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_invite_queue_v2 q WHERE q.connection_id=c.id)
 AND (a.connection_id IS NULL OR a.reviewed_at<>r.reviewed_at OR a.next_attempt_at<=t)
 ORDER BY a.checked_at NULLS FIRST,c.created_at,c.id LIMIT 1 FOR UPDATE OF c SKIP LOCKED;
 IF NOT FOUND THEN RETURN NULL; END IF;
 INSERT INTO pitacco_private.marketplace_99food_enrollment_attempt_v2 VALUES(x.id,x.reviewed_at,k,t,t+interval '10 minutes','checking')
 ON CONFLICT(connection_id) DO UPDATE SET reviewed_at=excluded.reviewed_at,claim=excluded.claim,
 checked_at=excluded.checked_at,next_attempt_at=excluded.next_attempt_at,result='checking';
 RETURN jsonb_build_object('connection_id',x.id,'store_id',x.store_id,'shop_id',x.external_shop_id,'claim',k);
END $$;

-- Final write rechecks the exact review under locks; an intervening rejection,
-- replacement invitation, expired claim or different shop cannot authorize.
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_prepare_reviewed_v2(
 p_store uuid,p_connection uuid,p_app text,p_app_shop text,p_shop text,p_name text,p_claim uuid
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE rev uuid;
BEGIN
 IF p_app IS DISTINCT FROM '5764607618813790295' OR p_app_shop IS DISTINCT FROM p_connection::text
 OR p_shop IS NULL OR p_shop='5764608224175853542' OR p_claim IS NULL THEN
  RAISE EXCEPTION 'ENROLLMENT_SCOPE';
 END IF;
 PERFORM 1 FROM public.stores WHERE id=p_store FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ENROLLMENT_STORE'; END IF;
 PERFORM 1 FROM pitacco_private.marketplace_connections_v2 c WHERE id=p_connection AND store_id=p_store
 AND provider='99food' AND environment='production' AND external_shop_id=p_shop AND state='pending' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ENROLLMENT_CONNECTION'; END IF;
 PERFORM 1 FROM pitacco_private.marketplace_99food_review_v2 r
 JOIN pitacco_private.marketplace_99food_enrollment_attempt_v2 a ON a.connection_id=r.connection_id AND a.reviewed_at=r.reviewed_at
 WHERE r.connection_id=p_connection AND r.decision='awaiting'
 AND coalesce(r.expires_at,r.reviewed_at+interval '7 days')>clock_timestamp()
 AND a.claim=p_claim AND a.result='checking' AND a.checked_at>clock_timestamp()-interval '4 minutes'
 AND EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=r.reviewed_by)
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_invite_queue_v2 q WHERE q.connection_id=r.connection_id)
 FOR UPDATE OF r,a;
 IF NOT FOUND THEN RAISE EXCEPTION 'ENROLLMENT_REVIEW_CHANGED'; END IF;
 rev:=pitacco_private.marketplace_99food_prepare_held_v2(p_store,p_connection,p_app,p_app_shop,p_shop,p_name);
 IF rev IS NULL THEN RAISE EXCEPTION 'ENROLLMENT_NOT_PREPARED'; END IF;
 UPDATE pitacco_private.marketplace_99food_enrollment_attempt_v2 SET result='prepared' WHERE connection_id=p_connection AND claim=p_claim;
 RETURN rev;
END $$;

CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_enrollment_unconfirmed_v2(p_connection uuid,p_claim uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
BEGIN
 UPDATE pitacco_private.marketplace_99food_enrollment_attempt_v2 SET result='unconfirmed'
 WHERE connection_id=p_connection AND claim=p_claim AND result='checking';
 RETURN FOUND;
END $$;

REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_enrollment_claim_v2(),
 pitacco_private.marketplace_99food_prepare_reviewed_v2(uuid,uuid,text,text,text,text,uuid),
 pitacco_private.marketplace_99food_enrollment_unconfirmed_v2(uuid,uuid)
 FROM PUBLIC,anon,authenticated,service_role;

-- Read-only administrative status. No provider data or invite links returned.
CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_enrollment_status_v2()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id',a.connection_id,
  'result',CASE WHEN a.result='checking' AND a.checked_at<=now()-interval '4 minutes' THEN 'unconfirmed' ELSE a.result END,
  'checked_at',a.checked_at,'next_attempt_at',a.next_attempt_at)),'[]'::jsonb)
  FROM pitacco_private.marketplace_99food_enrollment_attempt_v2 a
  JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=a.connection_id AND r.reviewed_at=a.reviewed_at
  WHERE r.decision='awaiting');
END $$;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_enrollment_status_v2() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_enrollment_status_v2() TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
