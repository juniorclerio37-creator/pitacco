// Pilot queue consumer; the server must explicitly authorize each store.
// One local durable ledger, with an independent server delivery ID per device.
import {mobileQueueEligible} from './mobilePrintBridge.mjs';
const terminal=new Set(['submitted','uncertain']);
const failure='Envio Android sem confirmação. Confira o papel antes de pedir segunda via.';
export async function processMobilePrintJob({job,storeId,device,call,rpc,render,isActive,independent=false}){
 const args={storeId,jobId:job?.id,sector:job?.sector};
 if(!isActive()||job?.store_id!==storeId||job?.device_id!==device||!['claimed','saved'].includes(job?.state))return 'skipped';
 const check=async()=>{
  if(!isActive())return false;
  const ids=await rpc(independent?'pitacco_device_print_authorized_ids':'pitacco_windows_print_authorized_ids',{p_store:storeId,p_device:device});
  return isActive()&&Array.isArray(ids)&&mobileQueueEligible(job,ids,storeId,device);
 };
 const ack=state=>independent?rpc('pitacco_ack_device_print',{p_store:storeId,p_job:job.id,p_device:device,p_state:state}):rpc('ack_print_job',{p_job:job.id,p_device:device,p_state:state,p_error:state==='uncertain'?failure:null});
 if(!await check())return 'skipped';
 const prior=await call('jobStatus',args);
 if(!isActive())return 'skipped';
 if(terminal.has(prior)){await ack(prior);return prior}
 if(job.state==='saved'&&prior!=='ready'){await ack('uncertain');return 'uncertain'}
 if(prior!==''&&prior!=='ready')return 'skipped';
 if(prior===''){
  const raster=await render(job);
  if(!await check())return 'skipped';
  const prepared=await call('prepare',{...args,raster});
  if(terminal.has(prepared)){await ack(prepared);return prepared}
  if(prepared!=='ready')throw Error('Fila local não preparada');
 }
 if(!isActive())return 'skipped';
 await ack('saved');
 if(!await check())return 'skipped';
 // The server issues this permit once only, even if its HTTP response is lost.
 // A false/unknown permit never authorizes bytes on the printer.
 let allowed;
 try{allowed=await rpc(independent?'pitacco_begin_device_print':'pitacco_android_begin_print',{p_store:storeId,p_device:device,p_job:job.id})}catch{
  await ack('uncertain');return 'uncertain';
 }
 if(allowed!==true||!isActive()){await ack('uncertain');return 'uncertain'}
 let state;
 try{state=await call('send',args)}catch{state='uncertain'}
 if(!terminal.has(state))state='uncertain';
 // Once a native send is attempted, never repeat it on a timeout.
 // Recover the durable native outcome on a later poll if the ACK fails.
 await ack(state);
 return state;
}
