// No IPC or network requests. Only a transient, store-scoped summary of the
// existing Operations read; no receipt, customer, or job identifiers are emitted.
export const QUEUE_HEALTH_EVENT='pitacco:windows-queue-health';
export function summarizeWindowsQueue(jobs){
 return Array.isArray(jobs)?{attention:jobs.some(j=>['error','uncertain'].includes(j.state))}:null;
}
export function publishWindowsQueueHealth(storeId,jobs){
 window.dispatchEvent(new CustomEvent(QUEUE_HEALTH_EVENT,{detail:{storeId,health:summarizeWindowsQueue(jobs),at:Date.now()}}));
}
export function currentQueueHealth(message,storeId,now=Date.now()){
 if(!message||message.storeId!==storeId||!Number.isFinite(message.at)||now-message.at<0||now-message.at>8000)return null;
 return typeof message.health?.attention==='boolean'?message.health:null;
}
