// Run only under the sandbox host lock. No 99Food POST path is called.
import {execFileSync} from 'node:child_process';
import {createSandboxPreparationAdapter} from '../supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs';
import {reconcileOfficial} from '../supabase/functions/_shared/99food-sandbox-reconcile.mjs';
const scope={environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:12000,maxBuffer:8*1024*1024}).trim();
const quote=v=>{
 if(typeof v==='number'&&Number.isSafeInteger(v))return String(v);
 if(typeof v==='string'&&v.length<=5000&&/^[A-Za-z0-9_+\/=.: -]+$/.test(v))return "'"+v+"'";
 throw Error('invalid_parameter');
};
const query=async(sql,p=[])=>{
 if(!/^SELECT\b/i.test(sql)||sql.includes(';'))throw Error('unexpected_sql');
 const bound=sql.replace(/\$(\d+)/g,(_,n)=>quote(p[Number(n)-1]));
 return {rows:JSON.parse(docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],"SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+bound+") q;\n"))};
};
try{
 if(process.argv.length!==3||!['--check','--once'].includes(process.argv[2])||process.env.PITACCO_99FOOD_CYCLE_LOCK!=='held')throw Error('lock_required');
 const {rows}=await query("SELECT id::text,store_id::text,source,request_id::text,status,receipt,created_at FROM public.orders WHERE store_id=$1::uuid AND source='99food' AND status IN ('pending','accepted') AND preparation_status<>'completed' AND receipt->'provider_sandbox'='true'::jsonb AND receipt->'is_test'='true'::jsonb AND receipt->'test'='true'::jsonb AND receipt->>'environment'='sandbox' AND receipt->>'logistics'='loja' ORDER BY created_at,id LIMIT 100",[scope.storeId]);
 if(process.argv[2]==='--check')console.log('99FOOD_RECONCILE_CHECK',JSON.stringify({active:rows.length}));
 else {
  // Bounded rotation covers older pending orders, including those missed by
  // webhook baseline. Prioritize outstanding cancellation requests.
  const {rows:requests}=await query("SELECT order_id::text FROM pitacco_private.food99_preparation_requests WHERE store_id=$1::uuid AND action='cancel' AND state IN ('queued','claimed','review')",[scope.storeId]);
  const pending=new Set(requests.map(r=>r.order_id)),selected=rows.filter(o=>pending.has(o.id));
  const rest=rows.filter(o=>!pending.has(o.id));
  const tick=Math.floor(Date.now()/15000);
  // Alternate priority and general passes; one unresolved request cannot
  // starve every other order, and no provider POST occurs in this scan.
  const pool=selected.length&&(!rest.length||tick%2===0)?selected:rest;
  const candidate=pool.length?pool[Math.floor(tick/2)%pool.length]:null;
  if(!candidate){console.log('99FOOD_RECONCILE idle');}
  else {
   const scoped={...scope,orderId:candidate.receipt.external_order_id};
   const adapter=createSandboxPreparationAdapter({query,pilotScope:scoped,enabled:true,getMasterKey:async()=>docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],''),authorize:async()=>false,legacyJournalExists:async()=>true});
   const result=await reconcileOfficial({scope:scoped,local:candidate},{
    detail:adapter.detail,
    cancel:async({scope:s,local,providerStatus,observedAt})=>(await query("SELECT pitacco_private.food99_reconcile_official_cancel($1::uuid,$2::uuid,$3::uuid,$4,$5::integer,$6::integer,$7::timestamptz) AS result",[s.storeId,local.id,local.request_id,s.orderId,local.receipt.provider_status,providerStatus,observedAt]))?.rows[0]?.result,
    updateFacts:async({scope:s,local,facts})=>(await query("SELECT pitacco_private.food99_apply_dispatch_facts($1::uuid,$2::uuid,$3::uuid,$4,$5::integer,convert_from(decode($6,'base64'),'UTF8')::jsonb) AS result",[s.storeId,local.id,local.request_id,s.orderId,local.receipt.provider_status,Buffer.from(JSON.stringify(facts)).toString('base64')]))?.rows[0]?.result
   });
   if(!result||!['active','cancelled','duplicate','review'].includes(result.status))throw Error('result_unconfirmed');
   console.log('99FOOD_RECONCILE',result.status);
  }
 }
}catch{console.error('99FOOD_RECONCILE_BLOQUEADO');process.exitCode=1;}
