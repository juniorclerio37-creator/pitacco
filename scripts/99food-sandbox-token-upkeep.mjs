#!/usr/bin/env node
// Private one-shot sandbox credential renewal. No changes to receiver state.
import {execFileSync} from 'node:child_process';
import {renewSandboxToken} from '../supabase/functions/_shared/99food-sandbox-token-upkeep.mjs';
import {createSandboxTransport} from '../supabase/functions/_shared/99food-sandbox-transport.mjs';
import {normalize99FoodOrder} from '../supabase/functions/_shared/99food-order-core.mjs';
const scope={environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
if(process.argv.length!==3||!['--check','--once','--probe-overlap','--parallel'].includes(process.argv[2])){console.error('USO: node scripts/99food-sandbox-token-upkeep.mjs --check|--once|--probe-overlap|--parallel');process.exit(2);}
const params=[scope.storeId,scope.appId,scope.shopId,scope.appShopId,scope.revision];
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:12000,maxBuffer:1024*1024}).trim();
const literal=v=>{
 if(typeof v==='number'&&Number.isSafeInteger(v))return String(v);
 if(typeof v==='string'&&v.length<=5600&&(/^[A-Za-z0-9_-]+$/.test(v)||/^\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:Z|[+-]\d\d(?::\d\d)?)$/.test(v)))return "'"+v+"'";
 throw Error('parameter_invalid');
};
const query=(sql,p=params)=>{
 if(!/^SELECT\b/.test(sql)||sql.includes(';'))throw Error('invalid_query');
 const bound=sql.replace(/\$(\d+)/g,(_,n)=>literal(p[Number(n)-1]));
 try{return JSON.parse(docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],"SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+bound+") q;\n"))[0];}
 catch{throw Error('database_unavailable')}
};
const inspect=async()=>query("SELECT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.account a JOIN pitacco_private.food99_intake_pilots p ON p.store_id=a.store_id AND p.enabled WHERE a.store_id=$1::uuid AND a.app_id=$2 AND a.shop_id=$3 AND a.app_shop_id=$4 AND a.revision=$5 AND a.enabled AND EXISTS(SELECT 1 FROM pitacco_99food_sandbox.enrollment e WHERE e.store_id=a.store_id)) AS ready,COALESCE((SELECT expiration_raw FROM pitacco_99food_sandbox.token_cache WHERE store_id=$1::uuid AND revision=$5),0) AS expiration");
try{
 if(process.argv[2]==='--check'){
  const p=await inspect();console.log('99FOOD_TOKEN_PREFLIGHT',JSON.stringify({ready:p?.ready===true,seconds:Math.max(0,Number(p?.expiration??0)-Math.floor(Date.now()/1000))}));console.log('SEM_POST_SEM_GRAVACAO');
 }else{
  let observeOldToken;
  const strictProbe=process.argv[2]==='--probe-overlap',parallel=process.argv[2]==='--parallel';
  if(parallel&&process.env.PITACCO_99FOOD_RENEWAL_LOCK!=='held')throw Error('renewal_lock_required');
  if(strictProbe&&(process.env.PITACCO_99FOOD_CYCLE_LOCK!=='held'||process.env.PITACCO_99FOOD_OVERLAP_PROBE!=='isolated'))throw Error('probe_lock_required');
  // Observe only a completed, sandbox-marked order when the pilot is idle.
  // Normal renewal is never contingent on this optional measurement.
  if(parallel||process.env.PITACCO_99FOOD_CYCLE_LOCK==='held'){
   try{
   const p=await inspect(),seconds=Number(p?.expiration)-Math.floor(Date.now()/1000);
   if(p?.ready!==true||!Number.isFinite(seconds)||seconds<300||seconds>=600)throw Error('probe_window_unavailable');
   const eligible=query("SELECT (SELECT count(*) FROM public.orders WHERE store_id=$1::uuid AND source='99food' AND status IN ('pending','accepted') AND preparation_status<>'completed') AS active,(SELECT count(*) FROM pitacco_private.food99_action_journal WHERE store_id=$1::uuid AND state IN ('reserved','api_acknowledged')) AS pending,(SELECT count(*) FROM pitacco_private.food99_preparation_requests WHERE store_id=$1::uuid AND state IN ('queued','claimed','review')) AS queue,(SELECT receipt->>'external_order_id' FROM public.orders WHERE store_id=$1::uuid AND source='99food' AND receipt->'provider_sandbox'='true'::jsonb AND receipt->'is_test'='true'::jsonb AND receipt->'test'='true'::jsonb AND receipt->>'environment'='sandbox' AND receipt->>'provider_status'='600' AND preparation_status='completed' ORDER BY created_at DESC LIMIT 1) AS order_id",[scope.storeId]);
   if((!parallel&&(Number(eligible?.active)!==0||Number(eligible?.pending)!==0||Number(eligible?.queue)!==0))||!/^[1-9][0-9]{0,18}$/.test(eligible?.order_id??''))throw Error('probe_order_scope_unavailable');
   const probeScope={...scope,orderId:eligible.order_id};
   observeOldToken=async({stage,token,expiration})=>{
    let accepted=false;
    try{
     const transport=createSandboxTransport({getToken:async()=>({...probeScope,token,expiration}),fetchImpl:(url,options)=>fetch(url,{...options,signal:AbortSignal.timeout(3000)})});
     const detail=await transport.detail(probeScope);
     accepted=(detail?.data?.is_test===true||detail?.data?.is_test===1)&&normalize99FoodOrder(detail,probeScope).status===600;
    }catch{}
    console.log('99FOOD_OLD_TOKEN_PROBE',stage,accepted?'accepted':'unconfirmed');
    return accepted;
   };
   }catch(e){if(strictProbe)throw e;}
  }
  const commit=async({lease,cipher,expiration})=>query("SELECT pitacco_private.food99_commit_token_upkeep($1::uuid,$2,$3,$4,$5::integer,$6::timestamptz,$7,$8::bigint) AS ok",[...params,lease,cipher,expiration])?.ok===true;
  const r=await renewSandboxToken({scope,enabled:true},{
   ...(observeOldToken?{observeOldToken,requireOverlapBaseline:strictProbe}:{}),
   inspect,reserve:async()=>query("SELECT pitacco_private.food99_reserve_token_upkeep($1::uuid,$2,$3,$4,$5::integer) AS lease")?.lease,
   getMasterKey:async()=>docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],''),
   commit,
   ...(parallel?{
    publishUsableOld:async input=>{
     const ok=await commit(input);
     if(ok)console.log('99FOOD_OVERLAP_CACHE_CONFIRMED');
     return ok;
    },
    closeOverlap:async({lease,expiration})=>query("SELECT pitacco_private.food99_close_old_overlap($1::uuid,$2::integer,$3::timestamptz,$4::bigint) AS ok",[scope.storeId,scope.revision,lease,expiration])?.ok===true
   }:{})
  });
  console.log('99FOOD_TOKEN_UPKEEP',r.status);
  if(r.status==='review')process.exitCode=1;
 }
}catch{console.error('99FOOD_TOKEN_UPKEEP_BLOQUEADO');process.exitCode=1;}
