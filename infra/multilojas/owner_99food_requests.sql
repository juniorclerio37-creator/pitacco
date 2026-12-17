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

CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_requests_v2()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object(
 'id',c.id,'store_id',c.store_id,'external_shop_id',c.external_shop_id,
 'slot',c.slot,'state',c.state,'created_at',c.created_at,
 'review_state',coalesce(r.decision,'pending'),'reviewed_at',r.reviewed_at,
 'verified',v.connection_id IS NOT NULL,'scope_enabled',coalesce(s.enabled,false)
 ) ORDER BY c.created_at),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c
 LEFT JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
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
 INSERT INTO pitacco_private.marketplace_99food_review_v2(connection_id,decision,authorization_url,reviewed_by)
 VALUES(p_connection,p_action,p_authorization_url,auth.uid())
 ON CONFLICT(connection_id) DO UPDATE SET decision=excluded.decision,
 authorization_url=excluded.authorization_url,reviewed_by=excluded.reviewed_by,reviewed_at=clock_timestamp();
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
 'id',c.id,'review_state',coalesce(r.decision,'pending'),
 'authorization_url',CASE WHEN c.state='pending' AND r.decision='awaiting' THEN r.authorization_url END,
 'verified',v.connection_id IS NOT NULL,'scope_enabled',coalesce(s.enabled,false)
 ) ORDER BY c.slot),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c
 LEFT JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_verified_activation_v2 v ON v.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id
 WHERE c.store_id=p_store AND c.provider='99food' AND c.environment='production' AND c.state<>'retired');
END;
$$;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_requests_v2(),public.pitacco_owner_99food_review_v2(uuid,text,text),public.pitacco_merchant_99food_review_v2(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_requests_v2(),public.pitacco_owner_99food_review_v2(uuid,text,text),public.pitacco_merchant_99food_review_v2(uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
