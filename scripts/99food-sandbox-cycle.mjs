// One bounded sandbox cycle; no activation, no unit changes, no production.
// The order cycle has its own host lock. Independent renewal is explicitly
// enabled only after installing the separate unit and SQL overlap revocation.
// Exact database leases still protect every provider action.
import {execFile,execFileSync,spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {dirname,resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {RENEWAL_MARGIN_SECONDS} from '../supabase/functions/_shared/99food-sandbox-token-upkeep.mjs';
const here=dirname(fileURLToPath(import.meta.url));
const fail=code=>{throw Error(code)};
export async function runCycle({inspect,intake,prepare,renew,legacyInactive,reconcile=async()=>null},mode='check'){
 const p=await inspect();
 const isolated=p?.intake?.pilot===true&&p.intake.receiver===true&&p.intake.blocked==='false'&&p.intake.plan_access==='ready'
 &&p.intake.printer===false&&p.intake.print_routes===false&&p.intake.push_devices===false
 &&Number(p.worker?.pilot)===1&&Number(p.worker?.push_devices)===0&&Number(p.worker?.print_routes)===0;
 const legacySafe=await legacyInactive();
 if(mode==='check')return {status:'check',isolated,legacySafe,tokenSeconds:Number(p?.intake?.token_seconds??0),reservations:Number(p?.intake?.reservations??0),review:Number(p?.worker?.review??0)};
 if(mode!=='once'||!isolated||!legacySafe)return {status:'blocked'};
 const seconds=Number(p.intake.token_seconds),leases=Number(p.intake.reservations);
 if(!Number.isFinite(seconds)||!Number.isInteger(leases)||leases<0)return {status:'blocked'};
 if(leases!==0)return {status:'waiting_lease'};
 // Do not start a long renewal while a received order or merchant intent
 // is waiting, provided the remaining lifetime covers a bounded work cycle
 // and a subsequent renewal. Below the hard margin renewal takes precedence.
 const pending=Number(p.intake.pending_events??0),queued=Number(p.worker.queued??0);
 if(!Number.isSafeInteger(pending)||pending<0||!Number.isSafeInteger(queued)||queued<0)return {status:'blocked'};
 const prioritizeWork=seconds>=360&&(pending>0||queued>0);
 // Schedule independent renewal when enabled; otherwise retain serial fallback.
 // Never delete an active lease.
 if(seconds<RENEWAL_MARGIN_SECONDS&&!prioritizeWork){
  const authLeases=Number(p.intake.auth_reservations??leases);
  if(!Number.isInteger(authLeases)||authLeases<0)return {status:'blocked'};
  if(authLeases===0){
   const renewal=await renew();
   if(renewal!=='99FOOD_TOKEN_UPKEEP reserved'||seconds<120)return {status:'renewal_cycle',renewal};
  }else if(seconds<120)return {status:'waiting_auth_cooldown'};
 }
 // With a known empty intake queue, a waiting merchant intent can skip
 // the idle intake subprocess, but not the second live scope check.
 if(p.intake.pending_events===0&&queued>0&&seconds>=120
 &&(Number(p.worker.review)===0||p.worker.order_isolation===true)){
  const q=await inspect();
  if(!await legacyInactive()||q?.intake?.pilot!==true||q?.intake?.receiver!==true
 ||q.intake.blocked!=='false'||q.intake.plan_access!=='ready'||q.intake.printer!==false
 ||q.intake.print_routes!==false||q.intake.push_devices!==false
 ||Number(q.intake.reservations)!==0||Number(q.intake.token_seconds)<120
 ||Number(q.worker?.pilot)!==1||(Number(q.worker?.review)!==0&&q.worker?.order_isolation!==true))return {status:'intake_only',intake:'NO_PENDING_INTAKE'};
  const action=await prepare();
  const reconciliation=await reconcile();
  return {status:'cycle',intake:'NO_PENDING_INTAKE',action,reconciliation};
 }
 const result=await intake();
 // Merchant actions recheck the official order before sending. An unrelated
 // periodic reconciliation must not delay a waiting action or a new order.
 const fast=(Number(p.worker.review)===0||p.worker.order_isolation===true)&&(queued>0||result==='99FOOD_INTAKE_RESULT admitted');
 let reconciliation=fast?null:await reconcile();
 // Before attempting any merchant POST, read the current scope/lease again.
 const q=await inspect();
 if(!await legacyInactive()||q?.intake?.pilot!==true||q?.intake?.receiver!==true
 ||q.intake.blocked!=='false'||q.intake.plan_access!=='ready'||q.intake.printer!==false
 ||q.intake.print_routes!==false||q.intake.push_devices!==false
 ||Number(q.intake.reservations)!==0||Number(q.intake.token_seconds)<120
 ||Number(q.worker?.pilot)!==1||(Number(q.worker?.review)!==0&&q.worker?.order_isolation!==true))return {status:'intake_only',intake:result};
 const action=await prepare();
 if(fast)reconciliation=await reconcile();
 return {status:'cycle',intake:result,action,reconciliation};
}
function script(name,mode,marker){
 const r=spawnSync(process.execPath,[resolve(here,name),mode],{encoding:'utf8',timeout:name==='99food-sandbox-token-upkeep.mjs'?225000:110000,maxBuffer:65536,stdio:['ignore','pipe','pipe']});
 if(r.error||r.status!==0)fail('child_unconfirmed');
 const lines=r.stdout.trim().split('\n');
 if(name==='99food-sandbox-token-upkeep.mjs')for(const line of lines){if(/^99FOOD_OLD_TOKEN_PROBE (before_refresh|refresh_accepted|before_new_token_read|new_token_observed) (accepted|unconfirmed)$/.test(line))console.log(line);}
 if(name==='99food-sandbox-worker.mjs'){
  for(const line of lines){
   if(/^99FOOD_ARRIVAL_PROBE /.test(line)){
    try{
     const v=JSON.parse(line.slice('99FOOD_ARRIVAL_PROBE '.length));
     if(['probe_observed','probe_rejected','probe_uncertain','probe_unconfirmed'].includes(v.status)&&['allocation','store_arrival','customer_arrival'].includes(v.phase)&&['info','pretrack'].includes(v.method)&&[200,400,500].includes(v.before)&&(v.after===null||Number.isSafeInteger(v.after))){
      console.log('99FOOD_ARRIVAL_PROBE',JSON.stringify({status:v.status,phase:v.phase,method:v.method,before:v.before,after:v.after}));
      return '99FOOD_ARRIVAL_PROBE '+v.status;
     }
    }catch{/* no raw output */}
   }
  }
 }
 if(marker){
  const line=lines.find(x=>x.startsWith(marker+' '));
  if(!line)fail('preflight_unconfirmed');return JSON.parse(line.slice(marker.length+1));
 }
 return lines.filter(x=>/^[A-Z0-9_]+(?: [a-z_]+)?$/.test(x)).slice(-1)[0]??'RESULT_UNCONFIRMED';
}
const legacyInactive=()=>['pitacco-99food-token-renewal.timer','pitacco-99food-token-renewal.service'].every(unit=>{
 try{
  const s=execFileSync('systemctl',['show','--property=ActiveState','--value',unit],{encoding:'utf8',timeout:5000,stdio:['ignore','pipe','ignore']}).trim();
  return s==='inactive'||s==='failed';
 }catch{return false}
});
// Only read-only preflights run concurrently. Provider mutations, journals
// and the second live authorization/lease check remain serialized.
function readPreflight(name,marker){
 return new Promise((ok,reject)=>execFile(process.execPath,[resolve(here,name),'--check'],{encoding:'utf8',timeout:20000,maxBuffer:65536},(error,stdout)=>{
  if(error)return reject(Error('preflight_unconfirmed'));
  try{
   const line=stdout.trim().split('\n').find(x=>x.startsWith(marker+' '));
   if(!line)fail('preflight_unconfirmed');
   ok(JSON.parse(line.slice(marker.length+1)));
  }catch{reject(Error('preflight_unconfirmed'));}
 }));
}
export async function inspectParallel(read=readPreflight){
 const [intake,worker]=await Promise.all([
  read('99food-sandbox-intake.mjs','99FOOD_INTAKE_PREFLIGHT'),
  read('99food-sandbox-worker.mjs','99FOOD_PREFLIGHT')
 ]);
 return {intake,worker};
}
const deps={
 inspect:()=>inspectParallel(),
 intake:()=>script('99food-sandbox-intake.mjs','--once'),
 reconcile:()=>script('99food-sandbox-reconcile.mjs','--once'),
 prepare:()=>script('99food-sandbox-worker.mjs','--once'),
 renew:()=>{
  if(process.env.PITACCO_99FOOD_ASYNC_RENEWAL!=='true')return script('99food-sandbox-token-upkeep.mjs','--once');
  execFileSync('systemctl',['start','--no-block','pitacco-99food-sandbox-upkeep.service'],{timeout:5000,stdio:['ignore','ignore','ignore']});
  return '99FOOD_TOKEN_UPKEEP scheduled';
 },
 legacyInactive
};
if(process.argv[1]&&import.meta.url===pathToFileURL(resolve(process.argv[1])).href){
 const args=process.argv.slice(2);
 if(args.length!==1||!['--check','--once'].includes(args[0])){console.error('USE_99FOOD_SANDBOX_CYCLE_SH');process.exitCode=2;}
 else if(process.env.PITACCO_99FOOD_CYCLE_LOCK!=='held'){console.error('USE_99FOOD_SANDBOX_CYCLE_SH');process.exitCode=2;}
 else try{const r=await runCycle(deps,args[0].slice(2));console.log('99FOOD_CYCLE',JSON.stringify(r));if(r.status==='blocked')process.exitCode=1;}
 catch{console.error('99FOOD_CYCLE_UNCONFIRMED');process.exitCode=1;}
}
