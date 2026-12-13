#!/usr/bin/env bash
# Install reviewed database objects, disabled. No provider mutation, webhook,
# printer, courier assignment or service startup. No existing order changes.
set +x
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]]
STAGE=/root/pitacco-migration/99food-production-stage-a1309e8
COFRE=/etc/pitacco/99food-production
[[ -d "$STAGE" && ! -L "$STAGE" && $(stat -c '%u:%a' "$STAGE") == 0:700 ]]
[[ -d "$COFRE" && ! -L "$COFRE" && $(stat -c '%u:%a' "$COFRE") == 0:700 ]]
exec 9>/root/pitacco-migration/99food-production-stage.lock
flock -n 9
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
for f in 99food-production-admission.sql 99food-production-actions.sql; do
 [[ -f "$STAGE/$f" && ! -L "$STAGE/$f" ]]
done
[[ $(git hash-object "$STAGE/99food-production-admission.sql") == 6f15ab222ef8edf83787383008d80cf85adce2d9 ]]
[[ $(git hash-object "$STAGE/99food-production-actions.sql") == 4595de36f6a802af8b4b6aa46decf2f62024f3e8 ]]
cd "$STAGE"
PYTHONDONTWRITEBYTECODE=1 python3 -c 'from token_reader import read_token; read_token()'
# Generate dedicated AES key once, using the existing host credential store.
KEY="$COFRE/inbox-key.cred"
if [[ ! -e "$KEY" && ! -L "$KEY" ]]; then
 python3 -c 'import os,sys;sys.stdout.buffer.write(os.urandom(32))' | systemd-creds encrypt --with-key=host --name=pitacco-99food-production-inbox-key - "$WORK/inbox-key.cred"
 chmod 0600 "$WORK/inbox-key.cred"
 install -o root -g root -m 0600 "$WORK/inbox-key.cred" "$KEY"
fi
[[ -f "$KEY" && ! -L "$KEY" && $(stat -c '%u:%a' "$KEY") == 0:600 ]]
PYTHONDONTWRITEBYTECODE=1 python3 -c 'from event_codec import host_codec; host_codec(); print("COFRE_FILA_VALIDADO")'
# Both reviewed scripts use one outer begin/commit. Refuse unknown revisions
# above, remove only these exact standalone lines, then run atomically.
{
 cat <<'SQL'
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='30s';
DO $preflight$
BEGIN
 IF to_regclass('pitacco_private.food99_production_pilot') IS NOT NULL
 OR to_regclass('pitacco_private.food99_production_actions') IS NOT NULL
 OR to_regclass('pitacco_private.food99_production_admissions') IS NOT NULL
 THEN RAISE EXCEPTION '99FOOD_PRODUCTION_SCHEMA_ALREADY_EXISTS'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.stores WHERE id='8732707e-e0e4-47af-b930-3e7d2d9042b9')
 THEN RAISE EXCEPTION '99FOOD_STORE_NOT_FOUND'; END IF;
END $preflight$;
SQL
 for f in 99food-production-admission.sql 99food-production-actions.sql; do
  sed -e '/^begin;$/d' -e '/^commit;$/d' "$STAGE/$f"
 done
 cat <<'SQL'
INSERT INTO pitacco_private.food99_production_pilot(store_id,enabled,actions_enabled,print_enabled,delivery_enabled)
VALUES('8732707e-e0e4-47af-b930-3e7d2d9042b9',false,false,false,false);
DO $checks$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 OR has_table_privilege('authenticated','pitacco_private.food99_production_actions','INSERT')
 OR has_table_privilege('service_role','pitacco_private.food99_production_admissions','INSERT')
 OR has_function_privilege('anon','public.pitacco_99food_production_request(uuid,text,integer,text)','EXECUTE')
 OR has_function_privilege('authenticated','pitacco_private.food99_production_reserve(uuid)','EXECUTE')
 THEN RAISE EXCEPTION '99FOOD_PRODUCTION_CHECK_FAILED'; END IF;
END $checks$;
NOTIFY pgrst, 'reload schema';
COMMIT;
SQL
} > "$WORK/install.sql"
# First rehearse the identical transaction with rollback on the actual schema.
# No inserts into real order, delivery or print tables.
sed 's/^COMMIT;$/ROLLBACK;/' "$WORK/install.sql" | docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1
docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1 < "$WORK/install.sql"
PYTHONDONTWRITEBYTECODE=1 python3 action_worker.py check
PYTHONDONTWRITEBYTECODE=1 python3 intake_worker.py check
echo 99FOOD_PRODUCTION_SCHEMA_INSTALLED_DISABLED
echo NO_WEBHOOK_NO_PROVIDER_MUTATION
