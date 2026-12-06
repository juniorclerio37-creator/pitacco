#!/usr/bin/env bash
# Safe positive-flow smoke test for VPS: creates one synthetic account in
# a transaction, exercises login/session/logout as anon and ALWAYS rolls back.
set -Eeuo pipefail
container="${PITACCO_DB_CONTAINER:-supabase-db}"
database="${PITACCO_DB_NAME:-postgres}"
dbuser="${PITACCO_DB_USER:-postgres}"
docker inspect "$container" --format '{{.State.Running}}' | grep -qx true
docker exec -i "$container" psql -X -q -v ON_ERROR_STOP=1 -U "$dbuser" -d "$database" -P pager=off <<'SQL'
BEGIN;
SET LOCAL statement_timeout = '25s';
-- Don't require or copy an existing customer's phone, token, or order.
DO $setup$
DECLARE
  v_store uuid;
  v_phone text;
  v_attempt integer;
BEGIN
  SELECT store_id INTO v_store
  FROM public.public_menu_settings
  WHERE slug='acaidolinho' AND enabled IS TRUE LIMIT 1;
  IF v_store IS NULL THEN
    RAISE EXCEPTION 'Loja de teste indisponível';
  END IF;
  -- Use a generated synthetic 11-digit number and abort on unexpected collision.
  FOR v_attempt IN 1..30 LOOP
    v_phone:='219'||lpad((floor(random()*100000000))::bigint::text,8,'0');
    EXIT WHEN NOT EXISTS (
      SELECT 1 FROM pitacco_private.customer_password_accounts
      WHERE store_id=v_store AND phone=v_phone
    );
  END LOOP;
  IF EXISTS (
    SELECT 1 FROM pitacco_private.customer_password_accounts
    WHERE store_id=v_store AND phone=v_phone
  ) THEN RAISE EXCEPTION 'Não foi possível gerar conta de teste isolada'; END IF;
  INSERT INTO pitacco_private.customer_password_accounts
    (store_id,phone,password_hash)
  VALUES (v_store,v_phone,extensions.crypt(
    'Pitacco-Smoke-Only-2026!',extensions.gen_salt('bf',12)
  ));
  PERFORM set_config('pitacco.smoke_phone',v_phone,true);
END
$setup$;

SET LOCAL ROLE anon;
-- Use a server-only setting; do not output the phone or session bearer token.
DO $smoke$
DECLARE
 v_login jsonb;
 v_resume jsonb;
 v_logout jsonb;
 v_after jsonb;
 v_phone text:=current_setting('pitacco.smoke_phone');
 v_token uuid;
BEGIN
 v_login:=public.pitacco_customer_phone_access(
  'acaidolinho',v_phone,'Pitacco-Smoke-Only-2026!','login'
 );
 IF v_login->>'active' IS DISTINCT FROM 'true' THEN
   RAISE EXCEPTION 'Login positivo recusado';
 END IF;
 IF jsonb_typeof(v_login->'orders') IS DISTINCT FROM 'array' THEN
   RAISE EXCEPTION 'Histórico não retornou uma lista';
 END IF;
 v_token:=(v_login->>'session')::uuid;
 IF v_token IS NULL THEN RAISE EXCEPTION 'Sessão não criada'; END IF;
 v_resume:=public.pitacco_customer_phone_access(
  p_slug=>'acaidolinho',p_action=>'resume',p_session=>v_token
 );
 IF v_resume->>'active' IS DISTINCT FROM 'true' THEN
   RAISE EXCEPTION 'Retomada da sessão válida falhou';
 END IF;
 v_logout:=public.pitacco_customer_phone_access(
  p_slug=>'acaidolinho',p_action=>'logout',p_session=>v_token
 );
 v_after:=public.pitacco_customer_phone_access(
  p_slug=>'acaidolinho',p_action=>'resume',p_session=>v_token
 );
 IF v_after->>'active' IS DISTINCT FROM 'false' THEN
   RAISE EXCEPTION 'Sessão continuou válida após sair';
 END IF;
 RAISE NOTICE 'OK: login com senha, histórico, retomar sessão e logout';
END
$smoke$;

ROLLBACK;
SQL
echo "Smoke test concluído com ROLLBACK. Nenhuma conta ou sessão de teste permanece."
