#!/usr/bin/env bash
set -euo pipefail
umask 077
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
REF=df77bc9b4b25f25259060f259b5bdc032afdca5e
STAGE=/root/pitacco-migration/99food-logistics-df77bc9/pacote
for c in gh git node systemctl flock docker python3; do command -v "$c" >/dev/null; done
[[ $(id -u) == 0 && -d "$BASE" && ! -e "$STAGE" ]]
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
[[ $(systemctl show -p WorkingDirectory --value pitacco-99food-sandbox-cycle.service) == "$BASE" ]]
[[ $(systemctl show -p Environment --value pitacco-99food-sandbox-cycle.service) == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
check_old(){
 while read -r hash path; do
  [[ -f "$BASE/$path" && ! -L "$BASE/$path" && $(git hash-object "$BASE/$path") == "$hash" ]] || { echo BASE_REVISION_MISMATCH "$path"; return 1; }
 done <<'OLD'
b95d8ac269ab0801c454640fb28d2e441104e3ec scripts/99food-sandbox-cycle.sh
5455e9abe9239d2abb3d2217dcfc1d7fb9839259 scripts/99food-sandbox-cycle.mjs
60270b89fb8004cd7c612ca0f282d9a0499c96d7 scripts/99food-sandbox-worker.mjs
41c5dbd8327ad016c09ec177088c83ac96152dac supabase/functions/_shared/99food-sandbox-preparation-worker.mjs
3694a5782884596bdd0deb08b98922c001f89b79 supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs
a809006e34a09dd64d08c19b3e54fbca9a171528 supabase/functions/_shared/99food-sandbox-action-executor.mjs
9a55b939bae8b0051a3a7e4b800f3f69af09bc22 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
18fe5b5a53abd051a20c723e9ba7080a5a981599 supabase/functions/_shared/99food-sandbox-transport.mjs
OLD
}
check_old
WORK=$(mktemp -d /root/pitacco-migration/food99-logistics-stage-XXXXXX)
trap 'echo "PRIVATE_STAGE_WORK: $WORK"' EXIT
mkdir -p "$WORK/pacote"
cp -a "$BASE/." "$WORK/pacote/"
while read -r hash path; do
 [[ -n "$hash" && -n "$path" ]]
 dest="$WORK/pacote/$path"
 mkdir -p "$(dirname "$dest")"
 [[ ! -L "$dest" ]]
 gh api "repos/juniorclerio37-creator/pitacco/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
 if [[ "$path" == *.mjs ]]; then node --check "$dest"; fi
done <<'MANIFEST'
1c00f00ad4dfe2d1d20e1152edaa049ab3bae866 docs/sql/99food-sandbox-arrival-probe.sql
480991d895b2747a3d83b2a9c7dd04086e388f1f docs/sql/99food-sandbox-departure-intents.sql
890054fddd2a645abfab7539b259ac04ee1580ee docs/sql/99food-sandbox-departure-journal.sql
ec89289f9559d430fd4357125be88842417ae15f docs/sql/99food-sandbox-departure-token.sql
a0c55e97930ee4706f950bb42f42b886a8fece09 docs/sql/99food-sandbox-local-readiness.sql
807063a111e8fdbc38418bd59a776b1ac708768e docs/sql/99food-sandbox-readiness-compatibility.sql
e94478b13a1071c59d75d8b6d53675667ff0a89c docs/sql/99food-sandbox-tracking.sql
ebe4e70d87f0db2904e1d8ff89f80154e1435295 scripts/99food-sandbox-cycle.mjs
4627b6c98091bb2e2de7e794fd7d577dbee8e482 scripts/99food-sandbox-worker.mjs
36634624085e2cc95d3a5cc45b8de0020fc7ab5f supabase/functions/_shared/99food-sandbox-action-executor.mjs
adfae22470e9def4da6df363c126bfc6c50b5d53 supabase/functions/_shared/99food-sandbox-arrival-probe.mjs
4f7aa09de16553288ca3f612f7c5ae040fa7d8a7 supabase/functions/_shared/99food-sandbox-departure-adapter.mjs
7f1ad6e19a2d5f50dc8dadf937d45a2420fe8026 supabase/functions/_shared/99food-sandbox-departure-worker.mjs
f38bbe0c7086d09a8a825ca3652a5da3b776eee8 supabase/functions/_shared/99food-sandbox-logistics.mjs
628706fde067e06b8d132677b4b7a447a7ccb9a3 supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs
c0d6587dd72a2eb0317f14130c1dc126b89eabfc supabase/functions/_shared/99food-sandbox-preparation-worker.mjs
99a3049b87ddbe0d86c7f984a11c179629a64fed supabase/functions/_shared/99food-sandbox-tracking-worker.mjs
MANIFEST
# No changes to active files. Hold both existing operational locks only
# during the short final schema transaction and recheck.
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
exec 8>>/root/pitacco-migration/99food-independent-upkeep.lock
flock -w 250 8
check_old
export PITACCO_99FOOD_CYCLE_LOCK=held
unset PITACCO_99FOOD_DEPARTURE_PILOT PITACCO_99FOOD_ARRIVAL_PROBE || true
node "$WORK/pacote/scripts/99food-sandbox-cycle.mjs" --check | python3 -c 'import json,sys; p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1]); assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True'
# Schema-only backup, root-only; no business rows or token contents.
docker exec -i supabase-db pg_dump -U postgres -d postgres --schema-only > "$WORK/schema-before.sql"
test -s "$WORK/schema-before.sql"
# All seven reviewed overlays in a single transaction, including assertions.
# If an installed function differs, RLS allows client inserts, or any SQL
# fails, PostgreSQL rolls back the entire transaction. Do not activate.
{
cat <<'SQL'
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
do $guard$
begin
 if to_regclass('pitacco_private.food99_departure_intents') is not null
 or to_regclass('pitacco_private.food99_local_ready_proofs') is not null
 or to_regclass('pitacco_private.food99_arrival_probe_enrollment') is not null
 then raise exception 'LOGISTICS_ALREADY_PRESENT';end if;
 if not (select relrowsecurity from pg_class where oid='public.operation_audit'::regclass)
 or exists(select 1 from pg_policies p cross join lateral unnest(p.roles) role_name
 where p.schemaname='public' and p.tablename='operation_audit' and p.cmd in ('ALL','INSERT')
 and (case when role_name='public' then true else pg_has_role('anon',role_name,'MEMBER') or pg_has_role('authenticated',role_name,'MEMBER') end))
 or exists(select 1 from pg_roles where rolname in ('anon','authenticated') and (rolsuper or rolbypassrls))
 or exists(select 1 from pg_class c join pg_roles r on r.oid=c.relowner where c.oid='public.operation_audit'::regclass and (pg_has_role('anon',r.rolname,'MEMBER') or pg_has_role('authenticated',r.rolname,'MEMBER')))
 then raise exception 'AUDIT_INSERT_SCOPE_UNSAFE';end if;
 if md5(pg_get_functiondef('pitacco_private.food99_guard_dispatch()'::regprocedure))<>'9bb1a2bb40d5ccb3907e2339dc679fc2'
 or md5(pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure))<>'3a4931ca582f59d4a8a20ecf5826df93'
 or md5(pg_get_functiondef('pitacco_private.food99_commit_preparation(uuid,integer)'::regprocedure))<>'c4d6c8c2a36b7083bd084f6d596ad0ce'
 or md5(pg_get_functiondef('pitacco_private.food99_record_action(uuid,text,integer,integer)'::regprocedure))<>'6c0771b6de8c7ed808eeb6068d9c8c33'
 or md5(pg_get_functiondef('pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer)'::regprocedure))<>'9eb07367f737b6687cbd92f9b0ae481c'
 then raise exception 'DATABASE_REVISION_MISMATCH';end if;
 if exists(select 1 from pitacco_private.food99_preparation_requests where state in ('queued','claimed','review'))
 or exists(select 1 from pitacco_private.food99_action_journal where state not in ('committed','invalid_code','superseded_cancelled'))
 then raise exception 'PENDING_OPERATIONS';end if;
end $guard$;
SQL
for n in departure-intents local-readiness readiness-compatibility departure-journal departure-token tracking arrival-probe; do
 sed -e '/^begin;[[:space:]]*$/d' -e '/^commit;[[:space:]]*$/d' "$WORK/pacote/docs/sql/99food-sandbox-$n.sql"
done
cat <<'SQL'
do $verify$
begin
 if exists(select 1 from pitacco_private.food99_departure_pilots)
 or exists(select 1 from pitacco_private.food99_arrival_probe_enrollment)
 or exists(select 1 from pitacco_private.food99_departure_intents)
 or has_function_privilege('authenticated','pitacco_private.food99_claim_arrival_probe(uuid,uuid,uuid,text,text,integer,text,bigint,bigint)','EXECUTE')
 then raise exception 'LOGISTICS_NOT_DISABLED';end if;
end $verify$;
commit;
SQL
} > "$WORK/disabled-install.sql"
# Prepare the isolated package before committing the schema; never change
# the active systemd unit or existing package.
mkdir -p "$(dirname "$STAGE")"
mv "$WORK/pacote" "$STAGE"
docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 < "$WORK/disabled-install.sql"
echo FOOD99_LOGISTICS_SCHEMA_INSTALLED_DISABLED
echo FOOD99_LOGISTICS_PACKAGE_STAGED
echo EXISTING_PACKAGE_AND_SERVICES_UNCHANGED
echo NO_PROVIDER_POST_NO_ORDER_CHANGE
