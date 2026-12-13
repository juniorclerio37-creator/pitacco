#!/usr/bin/env bash
set -euo pipefail
umask 077
BASE=/root/pitacco-migration/99food-logistics-df77bc9/pacote
REF=d2285215b84fdf9f3092fde0eb8a15a86b53ae42
UNIT=pitacco-99food-sandbox-cycle.service
[[ $(id -u) == 0 && $(systemctl show -p WorkingDirectory --value "$UNIT") == "$BASE" ]]
WORK=$(mktemp -d /root/pitacco-migration/food99-ready-fix-XXXXXX)
trap 'echo "PRIVATE_BACKUP: $WORK"' EXIT
for spec in '36634624085e2cc95d3a5cc45b8de0020fc7ab5f 7ec947d2b4a6cf956185ba2aac97ed2e4be83817 99food-sandbox-action-executor.mjs' 'c0d6587dd72a2eb0317f14130c1dc126b89eabfc 177fd0d87d3fb8c99af842948b36dd6745180b0a 99food-sandbox-preparation-worker.mjs'; do
 read -r old new file <<< "$spec"
 path="supabase/functions/_shared/$file"
 [[ -f "$BASE/$path" && ! -L "$BASE/$path" && $(git hash-object "$BASE/$path") == "$old" ]]
 gh api "repos/juniorclerio37-creator/pitacco/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$WORK/$file"
 [[ $(git hash-object "$WORK/$file") == "$new" ]]
 node --check "$WORK/$file"
done
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
export PITACCO_99FOOD_CYCLE_LOCK=held
export PITACCO_99FOOD_ASYNC_RENEWAL=true
export PITACCO_99FOOD_DEPARTURE_PILOT=true
export PITACCO_99FOOD_ARRIVAL_PROBE=true
check(){
 node "$BASE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c 'import json,sys; p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1]); assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True'
}
check
mkdir "$WORK/backup"
CHANGED=0
SUCCESS=0
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  for file in 99food-sandbox-action-executor.mjs 99food-sandbox-preparation-worker.mjs; do
   cp -a "$WORK/backup/$file" "$BASE/supabase/functions/_shared/$file" || rc=1
  done
 fi
 echo "PRIVATE_BACKUP: $WORK"
 exit "$rc"
}
trap cleanup EXIT
for file in 99food-sandbox-action-executor.mjs 99food-sandbox-preparation-worker.mjs; do
 cp -a "$BASE/supabase/functions/_shared/$file" "$WORK/backup/$file"
done
CHANGED=1
for file in 99food-sandbox-action-executor.mjs 99food-sandbox-preparation-worker.mjs; do
 install -o root -g root -m 0644 "$WORK/$file" "$BASE/supabase/functions/_shared/$file"
done
check
SUCCESS=1
echo READY_400_HOTFIX_INSTALLED
# Recovery is independent of installing the fix. Read the provider using
# the existing encrypted scoped credential reader; no external POST.
cd "$BASE"
node --input-type=module <<'JS'
import {execFileSync} from 'node:child_process';
import {createSandboxCredentialReader} from './supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs';
import {createSandboxTransport} from './supabase/functions/_shared/99food-sandbox-transport.mjs';
import {normalize99FoodOrder} from './supabase/functions/_shared/99food-order-core.mjs';
const scope={environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3,orderId:'5764709462220803681'};
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:20000,maxBuffer:8*1024*1024}).trim();
const sql=s=>docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=12000 -c lock_timeout=3000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],s);
const quote=v=>{if(Number.isSafeInteger(v))return String(v);if(typeof v==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(v))return "'"+v+"'";throw Error('invalid_parameter')};
const query=async(s,p=[])=>({rows:JSON.parse(sql("SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+s.replace(/\$(\d+)/g,(_,n)=>quote(p[Number(n)-1]))+") q;"))});
try{
 const {getToken}=createSandboxCredentialReader({query,pilotScope:scope,getMasterKey:async()=>docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],'')});
 const detail=createSandboxTransport({getToken});
 const raw=await detail.detail(scope);
 if(raw?.data?.is_test!==true&&raw?.data?.is_test!==1)throw Error('not_test');
 const observed=normalize99FoodOrder(raw,scope);
 if(observed.mode!=='own'||![400,500].includes(observed.status)){console.log('RECOVERY_SKIPPED_OFFICIAL_STATUS',observed.status);process.exitCode=2;}
 else{
 const at=Math.floor(Date.now()/1000);
 const out=sql("begin;\n"+`do $recover$
 declare o public.orders%rowtype; j pitacco_private.food99_action_journal%rowtype; q pitacco_private.food99_preparation_requests%rowtype;
 begin
 if to_timestamp(${at}) not between clock_timestamp()-interval '30 seconds' and clock_timestamp()+interval '5 seconds' then raise exception 'STALE_DETAIL';end if;
 select * into strict o from public.orders where store_id='${scope.storeId}'::uuid and source='99food' and receipt->>'external_order_id'='${scope.orderId}' for update;
 if o.status='accepted' and o.preparation_status='ready' and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb) then return;end if;
 if o.status is distinct from 'accepted' or o.preparation_status is distinct from 'preparing' or o.receipt->'provider_status' is distinct from '200'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 then raise exception 'LOCAL_SCOPE_CHANGED';end if;
 select * into strict q from pitacco_private.food99_preparation_requests where order_id=o.id and store_id=o.store_id and action='ready' and state='review' for update;
 select * into strict j from pitacco_private.food99_action_journal where order_id=o.id and store_id=o.store_id and action='ready' and state='unconfirmed' and expected_status=200 and provider_status=400 and acknowledged_at is not null and actor_id=q.actor_id and request_id=o.request_id and provider_order_id='${scope.orderId}' for update;
 if not exists(select 1 from pitacco_private.food99_action_journal a where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=j.provider_order_id and a.action='confirm' and a.state='committed' and a.provider_status=200 and a.provider_errno=0)
 or exists(select 1 from pitacco_private.food99_action_journal a where a.order_id=o.id and a.id<>j.id and a.state not in ('committed','invalid_code','superseded_cancelled'))
 or exists(select 1 from pitacco_private.food99_preparation_requests a where a.order_id=o.id and a.id<>q.id and a.state in ('queued','claimed','review'))
 or not exists(select 1 from public.store_members m where m.store_id=o.store_id and m.user_id=q.actor_id and m.role='gestor')
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 then raise exception 'RECOVERY_GUARD';end if;
 -- Acknowledged_at was recorded only after errno=0; the unconfirmed transition
 -- cleared provider_errno but retained that positive acknowledgement.
 update pitacco_private.food99_action_journal set state='api_acknowledged',provider_errno=0 where id=j.id;
 if not pitacco_private.food99_commit_preparation(j.id,${observed.status}) then raise exception 'COMMIT_REFUSED';end if;
 update pitacco_private.food99_preparation_requests set state='confirmed',resolved_at=clock_timestamp() where id=q.id and state='review';
 if not found then raise exception 'REQUEST_CHANGED';end if;
 end $recover$;
 select jsonb_build_object('order_id',o.receipt->>'external_order_id','preparation',o.preparation_status,'provider_status',o.receipt->'provider_status','deliveries',(select count(*) from public.deliveries d where d.order_id=o.id)) from public.orders o where o.store_id='${scope.storeId}' and o.receipt->>'external_order_id'='${scope.orderId}';
 commit;`);
 console.log('READY_RECOVERY_CONFIRMED',out);
 }
}catch{console.log('READY_RECOVERY_NOT_CONFIRMED_NO_POST');process.exitCode=2;}
JS
echo NO_PROVIDER_POST
