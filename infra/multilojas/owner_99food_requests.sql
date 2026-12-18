-- Administrative decisions never change provider authorization or runtime gates.
BEGIN;
SET LOCAL lock_timeout='5s';
CREATE TABLE IF NOT EXISTS pitacco_private.marketplace_99food_review_v2 (
 connection_id uuid PRIMARY KEY REFERENCES pitacco_private.marketplace_connections_v2(id),
 decision text NOT NULL CHECK (decision IN ('awaiting','rejected')),
 authorization_url text,
 reviewed_by uuid NOT NULL,
 reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK ((decision='awaiting' AND authorization_url IS NOT NULL) OR
        (decision='rejected' AND authorization_url IS NULL))
);
ALTER TABLE pitacco_private.marketplace_99food_review_v2 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.marketplace_99food_review_v2 FROM PUBLIC,anon,authenticated,service_role;

ALTER TABLE pitacco_private.marketplace_99food_review_v2 ADD COLUMN IF NOT EXISTS expires_at timestamptz;
CREATE TABLE IF NOT EXISTS pitacco_private.marketplace_99food_invite_queue_v2 (
 connection_id uuid PRIMARY KEY REFERENCES pitacco_private.marketplace_connections_v2(id),
 requested_by uuid NOT NULL,
 requested_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 claim uuid,
 claimed_at timestamptz,
 failed boolean NOT NULL DEFAULT false
);
ALTER TABLE pitacco_private.marketplace_99food_invite_queue_v2 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.marketplace_99food_invite_queue_v2 FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_invite_v2(p_connection uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 PERFORM 1 FROM pitacco_private.marketplace_connections_v2 c
 WHERE c.id=p_connection AND c.provider='99food' AND c.environment='production' AND c.state='pending' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Solicitação indisponível'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_invite_queue_v2 q
 WHERE q.connection_id=p_connection AND NOT q.failed AND (q.claim IS NULL OR q.claimed_at>clock_timestamp()-interval '2 minutes')) THEN
  RETURN true;
 END IF;
 -- An approved request is still pending until a validated URL is delivered.
 INSERT INTO pitacco_private.marketplace_99food_invite_queue_v2(connection_id,requested_by)
 VALUES(p_connection,auth.uid()) ON CONFLICT(connection_id) DO UPDATE SET
 requested_by=excluded.requested_by,requested_at=excluded.requested_at,claim=NULL,claimed_at=NULL,failed=false;
 -- An old invitation must not survive a new review.
 DELETE FROM pitacco_private.marketplace_99food_review_v2 WHERE connection_id=p_connection;
 RETURN true;
END $$;

-- Only trusted local database host processes can claim and complete requests.
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_invite_claim_v2()
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE c_id uuid; claim_id uuid:=gen_random_uuid();
BEGIN
 SELECT c.id INTO c_id FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_invite_queue_v2 q ON q.connection_id=c.id
 WHERE c.provider='99food' AND c.environment='production' AND c.state='pending'
 AND q.claim IS NULL AND NOT q.failed
 AND EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=q.requested_by)
 ORDER BY q.requested_at LIMIT 1 FOR UPDATE OF c SKIP LOCKED;
 IF NOT FOUND THEN RETURN NULL; END IF;
 UPDATE pitacco_private.marketplace_99food_invite_queue_v2
 SET claim=claim_id,claimed_at=clock_timestamp() WHERE connection_id=c_id AND claim IS NULL AND NOT failed;
 IF NOT FOUND THEN RETURN NULL; END IF;
 RETURN jsonb_build_object('connection_id',c_id,'claim',claim_id);
END $$;

CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_invite_finish_v2(p_connection uuid,p_claim uuid,p_url text,p_expires timestamptz)
RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE actor uuid;
BEGIN
 PERFORM 1 FROM pitacco_private.marketplace_connections_v2 c
 WHERE c.id=p_connection AND c.provider='99food' AND c.environment='production' AND c.state='pending' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT q.requested_by INTO actor FROM pitacco_private.marketplace_99food_invite_queue_v2 q
 WHERE q.connection_id=p_connection AND q.claim=p_claim AND NOT q.failed
 AND q.claimed_at>clock_timestamp()-interval '2 minutes'
 AND EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=q.requested_by) FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 IF p_url IS NULL AND p_expires IS NULL THEN
  UPDATE pitacco_private.marketplace_99food_invite_queue_v2 SET failed=true WHERE connection_id=p_connection;
  RETURN true;
 END IF;
 IF p_url IS NULL OR p_expires IS NULL OR p_expires<=clock_timestamp()
 OR p_expires>clock_timestamp()+interval '7 days 5 minutes'
 OR length(p_url)>4096 OR p_url COLLATE "C" !~ '^[!-~]+$'
 OR p_url !~ '^https://merchant[.]99app[.]com/pt-BR/manager/app-authorize[?]'
 OR position(chr(92) in p_url)>0 OR position('#' in p_url)>0
 THEN RAISE EXCEPTION 'Convite inválido'; END IF;
 INSERT INTO pitacco_private.marketplace_99food_review_v2(connection_id,decision,authorization_url,reviewed_by,expires_at)
 VALUES(p_connection,'awaiting',p_url,actor,p_expires)
 ON CONFLICT(connection_id) DO UPDATE SET decision=excluded.decision,authorization_url=excluded.authorization_url,
 reviewed_by=excluded.reviewed_by,reviewed_at=clock_timestamp(),expires_at=excluded.expires_at;
 DELETE FROM pitacco_private.marketplace_99food_invite_queue_v2 WHERE connection_id=p_connection;
 RETURN true;
END $$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_invite_claim_v2(),
 pitacco_private.marketplace_99food_invite_finish_v2(uuid,uuid,text,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_invite_v2(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_invite_v2(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_requests_v2()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object(
 'id',c.id,'store_id',c.store_id,'external_shop_id',c.external_shop_id,
 'slot',c.slot,'state',c.state,'created_at',c.created_at,
 'review_state',CASE WHEN q.connection_id IS NOT NULL THEN
 CASE WHEN q.failed OR q.claimed_at<=clock_timestamp()-interval '2 minutes'
 OR NOT EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=q.requested_by)
 THEN 'invite_failed' ELSE 'generating' END
 WHEN r.decision='awaiting' AND r.expires_at<=clock_timestamp() THEN 'expired'
 ELSE coalesce(r.decision,'pending') END,'reviewed_at',r.reviewed_at,
 'expires_at',r.expires_at,'verified',v.connection_id IS NOT NULL,'scope_enabled',coalesce(s.enabled,false)
 ) ORDER BY c.created_at),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c
 LEFT JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_invite_queue_v2 q ON q.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_verified_activation_v2 v ON v.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id
 WHERE c.provider='99food' AND c.environment='production' AND c.state<>'retired');
END;
$$;

CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_review_v2(p_connection uuid,p_action text,p_authorization_url text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('awaiting','rejected') THEN
  RAISE EXCEPTION 'Ação inválida';
 END IF;
 -- Only the invitation copied from the provider's portal; no arbitrary redirect,
 -- userinfo, port, backslash, whitespace, or non-HTTPS URL.
 IF p_action='awaiting' AND (
  p_authorization_url IS NULL OR length(p_authorization_url)>4096 OR
  p_authorization_url COLLATE "C" !~ '^[!-~]+$' OR
  p_authorization_url !~ '^https://[a-z0-9-]+([.][a-z0-9-]+)*[.]99app[.]com/[^[:space:][:cntrl:]]+$'
  OR position(chr(92) in p_authorization_url)>0
 ) THEN RAISE EXCEPTION 'Use o link oficial de autorização da 99Food'; END IF;
 IF p_action='rejected' AND p_authorization_url IS NOT NULL THEN RAISE EXCEPTION 'Ação inválida'; END IF;
 PERFORM 1 FROM pitacco_private.marketplace_connections_v2 c
 WHERE c.id=p_connection AND c.provider='99food' AND c.environment='production'
 AND c.state='pending' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Solicitação indisponível'; END IF;
 DELETE FROM pitacco_private.marketplace_99food_invite_queue_v2 WHERE connection_id=p_connection;
 INSERT INTO pitacco_private.marketplace_99food_review_v2(connection_id,decision,authorization_url,reviewed_by)
 VALUES(p_connection,p_action,p_authorization_url,auth.uid())
 ON CONFLICT(connection_id) DO UPDATE SET decision=excluded.decision,
 authorization_url=excluded.authorization_url,reviewed_by=excluded.reviewed_by,reviewed_at=clock_timestamp(),expires_at=NULL;
 RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.pitacco_merchant_99food_review_v2(p_store uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.is_store_manager(p_store) IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Sem permissão' USING ERRCODE='42501';
 END IF;
 RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',c.id,'review_state',CASE WHEN q.connection_id IS NOT NULL THEN
 CASE WHEN q.failed OR q.claimed_at<=clock_timestamp()-interval '2 minutes'
 OR NOT EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=q.requested_by)
 THEN 'invite_failed' ELSE 'generating' END
 WHEN r.decision='awaiting' AND r.expires_at<=clock_timestamp() THEN 'expired'
 ELSE coalesce(r.decision,'pending') END,
 'authorization_url',CASE WHEN c.state='pending' AND q.connection_id IS NULL AND r.decision='awaiting' AND (r.expires_at IS NULL OR r.expires_at>clock_timestamp()) THEN r.authorization_url END,
 'expires_at',r.expires_at,'verified',v.connection_id IS NOT NULL,'scope_enabled',coalesce(s.enabled,false)
 ) ORDER BY c.slot),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c
 LEFT JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_invite_queue_v2 q ON q.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_verified_activation_v2 v ON v.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id
 WHERE c.store_id=p_store AND c.provider='99food' AND c.environment='production' AND c.state<>'retired');
END;
$$;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_requests_v2(),public.pitacco_owner_99food_review_v2(uuid,text,text),public.pitacco_merchant_99food_review_v2(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_requests_v2(),public.pitacco_owner_99food_review_v2(uuid,text,text),public.pitacco_merchant_99food_review_v2(uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
