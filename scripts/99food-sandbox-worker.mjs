#!/usr/bin/env node
// Isolated pilot, using the existing Docker PostgreSQL and encrypted VPS cofre.
// Run as the existing VPS operator, never as a public HTTP service. No restarts,
// production enrollment, receiver changes, or token reservation mutation.
import {execFileSync} from 'node:child_process';
import {existsSync,lstatSync} from 'node:fs';
import {processPreparationRequest} from '../supabase/functions/_shared/99food-sandbox-preparation-worker.mjs';
import {processArrivalProbe} from '../supabase/functions/_shared/99food-sandbox-arrival-probe.mjs';
import {processTrackingSample} from '../supabase/functions/_shared/99food-sandbox-tracking-worker.mjs';
import {processDepartureIntent} from '../supabase/functions/_shared/99food-sandbox-departure-worker.mjs';
import {createSandboxDepartureAdapter} from '../supabase/functions/_shared/99food-sandbox-departure-adapter.mjs';
const pilotScope=Object.freeze({environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3});
const args=process.argv.slice(2);
if(args.length!==1||!['--check','--once'].includes(args[0])){console.error('USO: node scripts/99food-sandbox-worker.mjs --check|--once');process.exit(2);}
const quote=v=>{
 if(v===null)return 'NULL';
 if(typeof v==='number'&&Number.isSafeInteger(v))return String(v);
 if(typeof v!=='string'||!(/^[A-Za-z0-9_-]{1,128}$/).test(v))throw Error('invalid_sql_parameter');
 return "'"+v+"'";
};
const bind=(sql,p)=>sql.replace(/\$(\d+)/g,(_,i)=>{const index=Number(i)-1;if(index<0||index>=p.length)throw Error('missing_sql_parameter');return quote(p[index]);});
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:12000,maxBuffer:8*1024*1024}).trim();
const query=async(sql,p=[])=>{
 // All statements are fixed SELECTs in the reviewed worker, not supplied
 // by clients. Parameters have a strict alphabet; no credentials in SQL.
 if(!/^SELECT\b/i.test(sql)||sql.includes(';'))throw Error('unexpected_sql');
 const wrapped="SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+bind(sql,p)+") q;\n";
 try{return {rows:JSON.parse(docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose'],wrapped))};}
 catch(e){
  // psql stderr is private and never printed. Only the exact trigger error
  // proves that the reservation was rolled back before a provider POST.
  if(/^ERROR:\s+55000:\s+99FOOD_TOKEN_UNAVAILABLE\s*$/m.test(String(e?.stderr??''))){
   const rejected=Error('99FOOD_TOKEN_UNAVAILABLE');rejected.code='55000';throw rejected;
  }
  throw Error('database_unavailable');
 }
};
async function preflight(){
 const {rows}=await query("SELECT (SELECT count(*) FROM pitacco_99food_sandbox.account a WHERE store_id=$1::uuid AND app_id=$2 AND shop_id=$3 AND app_shop_id=$4 AND revision=$5 AND (enabled=false OR EXISTS(SELECT 1 FROM pitacco_private.food99_intake_pilots ip WHERE ip.store_id=a.store_id AND ip.enabled))) AS account,(SELECT count(*) FROM pitacco_99food_sandbox.enrollment WHERE store_id=$1::uuid) AS enrollment,(SELECT count(*) FROM pitacco_99food_sandbox.token_cache WHERE store_id=$1::uuid AND revision=$5) AS tokens,(SELECT coalesce(max(expiration_raw-floor(extract(epoch FROM now()))),0) FROM pitacco_99food_sandbox.token_cache WHERE store_id=$1::uuid AND revision=$5) AS token_seconds,(SELECT count(*) FROM pitacco_99food_sandbox.token_gate g WHERE g.app_id=$2 AND g.reserved_until>clock_timestamp() AND NOT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.token_cache t WHERE t.store_id=$1::uuid AND t.revision=$5 AND g.operation IN ('get','refresh') AND t.upkeep_confirmed_lease IS NOT NULL AND g.reserved_until=t.upkeep_confirmed_lease AND t.upkeep_confirmed_at IS NOT NULL AND t.updated_at=t.upkeep_confirmed_at)) AS reservations,(SELECT count(*) FROM pitacco_99food_sandbox.token_gate WHERE app_id=$2 AND reserved_until>clock_timestamp()) AS auth_reservations,(SELECT count(*) FROM pitacco_private.food99_preparation_pilots WHERE store_id=$1::uuid AND enabled) AS pilot,(SELECT count(*) FROM pitacco_private.food99_preparation_requests WHERE store_id=$1::uuid AND state='queued') AS queued,(SELECT count(*) FROM pitacco_private.food99_preparation_requests WHERE store_id=$1::uuid AND state IN ('claimed','review')) AS review,(strpos(pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure),'prior.order_id=food99_preparation_requests.order_id')>0 AND strpos(pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure),'j.order_id=food99_preparation_requests.order_id')>0) AS order_isolation,(SELECT count(*) FROM pitacco_private.merchant_push_devices WHERE store_id=$1::uuid AND expires_at>now()) AS push_devices,(SELECT count(*) FROM pitacco_private.device_print_routes WHERE store_id=$1::uuid AND enabled) AS print_routes,pitacco_private.control_store_order_gate($1::uuid)->>'orders_blocked' AS blocked,pitacco_private.control_store_order_gate($1::uuid)->>'plan_access' AS plan_access",[pilotScope.storeId,pilotScope.appId,pilotScope.shopId,pilotScope.appShopId,pilotScope.revision]);
 const p=rows[0];if(!p||Number(p.account)!==1||Number(p.enrollment)!==1||Number(p.tokens)!==1||p.blocked!=='false'||p.plan_access!=='ready')throw Error('sandbox_scope_not_ready');
 // Until printer/courier isolation is homologated, keep this pilot isolated.
 if(Number(p.push_devices)!==0||Number(p.print_routes)!==0)throw Error('device_isolation_not_verified');
 return p;
}
async function authorize({scope,actorId,localId,action,phase}){
 if(scope.storeId!==pilotScope.storeId||!['confirm','ready','cancel'].includes(action))return false;
 if(actorId===null){
  if(action!=='confirm')return false;
  const {rows}=await query("SELECT EXISTS(SELECT 1 FROM pitacco_private.food99_preparation_requests r JOIN pitacco_private.food99_preparation_pilots p ON p.store_id=r.store_id AND p.enabled WHERE r.store_id=$1::uuid AND r.order_id=$2::uuid AND r.action='confirm' AND r.actor_id IS NULL AND r.state='claimed' AND ($3::integer=1 OR (pitacco_private.food99_auto_policy(r.store_id) AND r.created_at>=clock_timestamp()-interval '120 seconds'))) AS allowed",[scope.storeId,localId,phase==='commit'?1:0]);
  return rows[0]?.allowed===true;
 }
 const {rows}=await query("SELECT EXISTS(SELECT 1 FROM public.store_members m JOIN auth.users u ON u.id=m.user_id JOIN pitacco_private.food99_preparation_pilots p ON p.store_id=m.store_id AND p.enabled JOIN pitacco_private.food99_preparation_requests r ON r.store_id=m.store_id AND r.actor_id=m.user_id AND r.order_id=$3::uuid AND r.action=$4 AND r.state='claimed' WHERE m.store_id=$1::uuid AND m.user_id=$2::uuid AND m.role='gestor' AND (u.banned_until IS NULL OR u.banned_until<=now())) AS allowed",[scope.storeId,actorId,localId,action]);
 return rows[0]?.allowed===true;
}
async function legacyJournalExists({scope,action}){
 if(!['confirm','ready','cancel'].includes(action)||!(/^[1-9][0-9]{0,18}$/).test(scope.orderId))return true;
 const dir='/root/pitacco-migration/99food-sandbox-'+action+'-journal';
 if(!existsSync(dir))return false;
 const st=lstatSync(dir);if(!st.isDirectory()||st.isSymbolicLink())return true;
 return existsSync(dir+'/'+scope.appId+'-'+scope.shopId+'-'+scope.orderId+'.json');
}
const logisticsEnabled=process.env.PITACCO_99FOOD_DEPARTURE_PILOT==='true'&&process.env.PITACCO_99FOOD_CYCLE_LOCK==='held';
const getMasterKey=async()=>docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],'');
async function consumeDeparture(){
 if(!logisticsEnabled)return {status:'idle'};
 // Preserve the legacy filesystem guards; a prior Ready may already have
 // moved an old order to 400. Never dispatch such an order anew.
 const checkLegacy=async({scope,action})=>{
  if(action!=='dispatch'||!(/^[1-9][0-9]{0,18}$/).test(scope.orderId))return true;
  if(await legacyJournalExists({scope,action:'ready'}))return true;
  const dir='/root/pitacco-migration/99food-sandbox-dispatch-journal';
  if(!existsSync(dir))return false;
  const st=lstatSync(dir);if(!st.isDirectory()||st.isSymbolicLink())return true;
  return existsSync(dir+'/'+scope.appId+'-'+scope.shopId+'-'+scope.orderId+'.json');
 };
 return processDepartureIntent({enabled:true,pilotScope,query,createAdapter:async({scope,intent})=>createSandboxDepartureAdapter({enabled:true,query,pilotScope:scope,intent,getMasterKey,legacyJournalExists:checkLegacy})});
}
try{
 const p=await preflight();
 if(args[0]==='--check'){console.log('99FOOD_PREFLIGHT',JSON.stringify(p));console.log('SEM_POST_SEM_GRAVACAO');}
 else if(Number(p.pilot)!==1){console.log('PILOTO_DESATIVADO');}
 else if(Number(p.reservations)!==0||Number(p.token_seconds)<120){console.log('TOKEN_OU_RESERVA_AGUARDANDO_SEM_CONSUMIR_FILA');}
 else if(Number(p.review)>0&&p.order_isolation!==true){console.log('RECONCILIACAO_PENDENTE_NAO_CONSUMIR_FILA');}
 else{
  if(Number(p.queued)===0||p.order_isolation===true){
   const {rows}=await query('SELECT pitacco_private.food99_enqueue_automatic($1::uuid)::text AS id',[pilotScope.storeId]);
   if(!rows[0]?.id&&Number(p.queued)===0){
    const departure=await consumeDeparture();
    if(departure.status==='idle'){
     if(logisticsEnabled&&process.env.PITACCO_99FOOD_ARRIVAL_PROBE==='true'){
      for(const method of ['info','pretrack']){
       const probe=await processArrivalProbe({enabled:true,pilotScope,query,getMasterKey,method});
       if(probe.status!=='idle'&&probe.status!=='probe_deferred'){
        console.log('99FOOD_ARRIVAL_PROBE',JSON.stringify(probe));process.exit(0);
       }
      }
     }
     const tracking=logisticsEnabled?await processTrackingSample({enabled:true,pilotScope,query,getMasterKey}):{status:'idle'};
     if(tracking.status==='idle')console.log('FILA_VAZIA');
     else console.log('99FOOD_TRACKING_RESULT',tracking.status);
    }else console.log('99FOOD_DEPARTURE_RESULT',departure.status);
    process.exit(0);
   }
  }
  const result=await processPreparationRequest({query,pilotScope,enabled:true,authorize,legacyJournalExists,getMasterKey,localReadinessEnabled:logisticsEnabled});
  console.log('99FOOD_RESULTADO',result.status);
 }
}catch(e){console.error('99FOOD_WORKER_BLOQUEADO',/^[a-z_]{1,80}$/.test(e?.message||'')?e.message:'internal_failure');process.exitCode=1;}
