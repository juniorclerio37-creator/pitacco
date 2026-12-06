#!/usr/bin/env bash
# Production safety patch, distinct from the two migrations ALREADY applied.
# --check: read-only. --apply: backup + both new SQL patches atomically, explicit gate.
set -Eeuo pipefail
umask 077
mode="${1:---check}"
[[ "$mode" == "--check" || "$mode" == "--apply" ]] || { echo "Use --check or --apply" >&2; exit 2; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sql="$root/supabase/migrations/20261205215000_no_code_digital_checkout_only.sql"
ifood="$root/supabase/migrations/20261205215500_ifood_courier_terminal_event_race.sql"
test -s "$sql"
test -s "$ifood"
container="${PITACCO_DB_CONTAINER:-supabase-db}"
docker inspect "$container" -f '{{.State.Running}}' | grep -qx true
psql_cmd=(docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -P pager=off)
echo "Checking digital-menu-only patch prerequisites (read-only)..."
"${psql_cmd[@]}" <<'SQL'
DO $check$
DECLARE def text;
BEGIN
 IF current_database()<>'postgres'
 OR to_regclass('public.public_checkouts') IS NULL
 OR to_regprocedure('public.pitacco_driver_complete_without_code(uuid)') IS NULL
 OR to_regclass('pitacco_private.ifood_events') IS NULL
 OR to_regclass('pitacco_private.ifood_order_links') IS NULL
 OR to_regprocedure('public.pitacco_courier_session_ready()') IS NULL
 THEN RAISE EXCEPTION 'Expected live Pitacco database or previous migrations missing'; END IF;
 SELECT pg_get_functiondef('public.pitacco_driver_complete_without_code(uuid)'::regprocedure) INTO def;
 IF position('public.public_checkouts checkout' in def)>0 THEN
  RAISE EXCEPTION 'Digital-only patch already present; do not reapply';
 END IF;
 IF position('if not found or purchase.source<>''proprio'' then' in def)=0 THEN
  RAISE EXCEPTION 'Unexpected function body; manual review needed';
 END IF;
END $check$;
SQL
if [[ "$mode" == "--check" ]]; then
 echo "PRECHECK PASS; no production changes made"
 exit 0
fi
[[ "${PITACCO_CONFIRM_DIGITAL_ONLY:-}" == "YES" ]] || {
 echo "Apply blocked. Export PITACCO_CONFIRM_DIGITAL_ONLY=YES after verification." >&2; exit 3;
}
backup_dir="${PITACCO_BACKUP_DIR:-/root/pitacco-migration}"
mkdir -p "$backup_dir"
backup="$backup_dir/pitacco-before-digital-only-$(date -u +%Y%m%dT%H%M%SZ).dump"
docker exec "$container" pg_dump -U postgres -d postgres -Fc --no-owner --no-acl > "$backup"
test -s "$backup"
docker exec -i "$container" pg_restore -l < "$backup" >/dev/null
echo "Backup validated: $backup"
cat "$sql" "$ifood" | "${psql_cmd[@]}" -1 -f -
"${psql_cmd[@]}" <<'SQL'
DO $check$
DECLARE def text;
BEGIN
 SELECT pg_get_functiondef('public.pitacco_driver_complete_without_code(uuid)'::regprocedure) INTO def;
 IF position('public.public_checkouts checkout' in def)=0
 OR to_regprocedure('public.pitacco_driver_cardapio_no_code_eligible(uuid)') IS NULL
 OR to_regprocedure('public.pitacco_driver_ifood_completion_status(uuid)') IS NULL
 OR NOT EXISTS(select 1 from pg_trigger
  where tgname='pitacco_ifood_terminal_order_receipt_sync' and not tgisinternal)
 THEN RAISE EXCEPTION 'Digital-only patch failed postcheck'; END IF;
 IF has_function_privilege('anon','public.pitacco_driver_cardapio_no_code_eligible(uuid)','execute')
 THEN RAISE EXCEPTION 'Anon may execute courier eligibility'; END IF;
END $check$;
SQL
echo "Digital-only and iFood event-race patches applied. Frontend/app release remains separate."
