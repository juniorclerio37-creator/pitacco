#!/usr/bin/env bash
set -euo pipefail
umask 077
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
STAGE=/root/pitacco-migration/99food-logistics-df77bc9/pacote
UNIT=pitacco-99food-sandbox-cycle.service
TIMER=pitacco-99food-sandbox-cycle.timer
DROP=/etc/systemd/system/$UNIT.d
CONF="$DROP/90-logistics-pilot.conf"
[[ $(id -u) == 0 && -d "$STAGE" && ! -e "$CONF" ]]
for c in git node systemctl flock docker python3; do command -v "$c" >/dev/null; done
systemctl is-active --quiet "$TIMER"
[[ $(systemctl show -p WorkingDirectory --value "$UNIT") == "$BASE" ]]
[[ $(systemctl show -p ExecStart --value "$UNIT") == *"$BASE/scripts/99food-sandbox-cycle.sh"* ]]
[[ $(systemctl show -p Environment --value "$UNIT") == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
while read -r hash path; do
 [[ -f "$STAGE/$path" && ! -L "$STAGE/$path" && $(git hash-object "$STAGE/$path") == "$hash" ]] || { echo STAGE_HASH_MISMATCH "$path"; exit 1; }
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
b95d8ac269ab0801c454640fb28d2e441104e3ec scripts/99food-sandbox-cycle.sh
9a55b939bae8b0051a3a7e4b800f3f69af09bc22 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
18fe5b5a53abd051a20c723e9ba7080a5a981599 supabase/functions/_shared/99food-sandbox-transport.mjs
MANIFEST
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
# Do not acquire the independent renewal lock: this job does not modify
# tokens or the renewal service. Existing renewal remains independent.
export PITACCO_99FOOD_CYCLE_LOCK=held
export PITACCO_99FOOD_DEPARTURE_PILOT=true
export PITACCO_99FOOD_ARRIVAL_PROBE=true
export PITACCO_99FOOD_ASYNC_RENEWAL=true
node "$STAGE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c 'import json,sys; p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1]); assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True'
# Keep the old package unchanged. Only the cycle unit is switched.
# The lock prevents either version from processing during the change.
mkdir -p "$DROP"
[[ ! -e "$CONF" ]]
CHANGED=0
SUCCESS=0
DB_TRIED=0
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$SUCCESS" == 0 ]]; then
  set +e
  # No provider work can have run while the cycle lock is held.
  if [[ "$DB_TRIED" == 1 ]]; then
   docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
update pitacco_private.food99_departure_pilots set enabled=false
where store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid;
SQL
   if [[ $? != 0 ]]; then echo ACTIVATION_DATABASE_REVIEW_REQUIRED; exit 1; fi
  fi
  if [[ "$CHANGED" == 1 ]]; then rm -f "$CONF"; systemctl daemon-reload || rc=1; fi
  echo ACTIVATION_NOT_CONFIRMED
 fi
 exit "$rc"
}
trap cleanup EXIT
TMP=$(mktemp "$DROP/.logistics.XXXXXX")
cat > "$TMP" <<EOF
[Service]
WorkingDirectory=$STAGE
ExecStart=
ExecStart=/bin/bash $STAGE/scripts/99food-sandbox-cycle.sh --once
Environment=PITACCO_99FOOD_DEPARTURE_PILOT=true
Environment=PITACCO_99FOOD_ARRIVAL_PROBE=true
EOF
chmod 0644 "$TMP"
CHANGED=1
mv "$TMP" "$CONF"
systemctl daemon-reload
[[ $(systemctl show -p WorkingDirectory --value "$UNIT") == "$STAGE" ]]
[[ $(systemctl show -p ExecStart --value "$UNIT") == *"$STAGE/scripts/99food-sandbox-cycle.sh"* ]]
for env in PITACCO_99FOOD_DEPARTURE_PILOT=true PITACCO_99FOOD_ARRIVAL_PROBE=true PITACCO_99FOOD_ASYNC_RENEWAL=true; do
 [[ $(systemctl show -p Environment --value "$UNIT") == *"$env"* ]]
done
systemctl is-active --quiet "$TIMER"
# Enable only the reviewed sandbox shop, only orders created after cutover.
# No experiment is enrolled yet; it requires a specific order and real ETA.
DB_TRIED=1
docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
begin;
set local lock_timeout='3s';
set local statement_timeout='20s';
do $guard$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
begin
 if exists(select 1 from pitacco_private.food99_departure_pilots)
 or exists(select 1 from pitacco_private.food99_departure_intents)
 or exists(select 1 from pitacco_private.food99_arrival_probe_enrollment)
 or exists(select 1 from pitacco_private.food99_local_ready_proofs)
 then raise exception 'PILOT_NOT_EMPTY';end if;
 if not exists(select 1 from pitacco_99food_sandbox.account a where a.store_id=s and a.enabled and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453' and a.app_shop_id='10001' and a.revision=3)
 or not exists(select 1 from pitacco_99food_sandbox.enrollment e where e.store_id=s)
 or not exists(select 1 from pitacco_private.food99_dispatch_pilots p where p.store_id=s and p.enabled)
 or not exists(select 1 from pitacco_private.food99_preparation_pilots p where p.store_id=s and p.enabled)
 or pitacco_private.control_store_order_gate(s)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(s)->>'plan_access' is distinct from 'ready'
 then raise exception 'SANDBOX_SCOPE_NOT_READY';end if;
 if exists(select 1 from pitacco_private.food99_preparation_requests where state in ('queued','claimed','review'))
 or exists(select 1 from pitacco_private.food99_action_journal where state not in ('committed','invalid_code','superseded_cancelled'))
 then raise exception 'PENDING_OPERATIONS';end if;
 insert into pitacco_private.food99_departure_pilots(store_id,enabled,cutover_at)
 values(s,true,clock_timestamp());
end $guard$;
select jsonb_build_object('pilot_enabled',enabled,'cutover_at',cutover_at,'enrolled_probes',0)
from pitacco_private.food99_departure_pilots;
commit;
SQL
SUCCESS=1
echo FOOD99_LOGISTICS_PILOT_ACTIVE_NEW_SANDBOX_ORDERS
echo OLD_ORDERS_UNCHANGED
echo ARRIVAL_PROBE_NOT_ENROLLED
echo NO_PROVIDER_POST
