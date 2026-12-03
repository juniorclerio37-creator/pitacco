// Transient, store-scoped operational summary only; durable job history stays intact.
export const QUEUE_HEALTH_EVENT='pitacco:windows-queue-health';
export const RECENT_FAILURE_MS=15*60*1000;
const obsolete='Pedido fora da fila automática atual. Solicite nova reimpressão se necessário.';
function timestamp(job){
 const n=job?.updated_at;
 return typeof n==='number'&&Number.isSafeInteger(n)&&n>0?n*1000:null;
}
export function summarizeWindowsQueue(jobs,now=Date.now()){
 if(!Array.isArray(jobs))return null;
 const success=new Map();
 for(const job of jobs){
  const at=timestamp(job);
  if(job.state==='submitted'&&typeof job.printer==='string'&&job.printer&&at!==null&&at<=now)
   success.set(job.printer,Math.max(success.get(job.printer)||0,at));
 }
 const attention=jobs.some(job=>{
  if(!['error','uncertain'].includes(job.state))return false;
  // Intentional rejection of an old order is not a spooler failure.
  if(job.state==='error'&&job.error===obsolete)return false;
  const at=timestamp(job);
  // Unknown metadata or a future timestamp must not turn an error into green.
  if(at===null||at>now)return true;
  if(now-at>RECENT_FAILURE_MS)return false;
  // A later successful submission to the SAME Windows queue proves recovery of submission, not paper output.
  return !(typeof job.printer==='string'&&job.printer&&(success.get(job.printer)||0)>at);
 });
 return {attention};
}
export function publishWindowsQueueHealth(storeId,jobs){
 const at=Date.now();
 window.dispatchEvent(new CustomEvent(QUEUE_HEALTH_EVENT,{detail:{storeId,health:summarizeWindowsQueue(jobs,at),at}}));
}
export function currentQueueHealth(message,storeId,now=Date.now()){
 if(!message||message.storeId!==storeId||!Number.isFinite(message.at)||now-message.at<0||now-message.at>8000)return null;
 return typeof message.health?.attention==='boolean'?message.health:null;
}
