import {reconcile99EntregaEvent} from './integration-99entrega-reconciliation.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const attentionReasons=new Set(['unbound_event','binding_mismatch','replacement_requires_confirmation','terminal_conflict','status_regression','authentication_rejected','invalid_response','unverified_context']);
// A trusted worker resolves credentials for the exact verified sandbox account.
// The function processes a bounded batch; no scheduling or live dispatch here.
export async function process99EntregaReconciliation({accountId,claim,finish,getToken,fetcher=fetch,limit=5}){
 if(!uuid.test(accountId||'')||typeof claim!=='function'||typeof finish!=='function'||typeof getToken!=='function'||!Number.isSafeInteger(limit)||limit<1||limit>20)throw Error('invalid_worker_context');
 const totals={claimed:0,reconciled:0,attention:0,retry:0};
 for(let i=0;i<limit;i++){
  const job=await claim(accountId);
  if(job===null)break;
  if(job?.skipped===true&&job.reason==='unbound_event'){totals.attention++;continue}
  if(!uuid.test(job?.lease||'')||job.event?.accountId!==accountId||job.binding?.accountId!==accountId||job.binding?.environment!=='sandbox'||job.binding?.environmentVerified!==true)throw Error('invalid_claim');
  totals.claimed++;
  let result;
  try{
   const r=await reconcile99EntregaEvent(job.event,job.binding,{getToken,fetcher});
   result=r.state==='reconciled'?{p_lease:job.lease,p_result:'reconciled',p_status:r.status,p_reason:null}:{p_lease:job.lease,p_result:'attention',p_status:null,p_reason:r.reason};
  }catch(e){
   const reason=attentionReasons.has(e.message)?e.message:e.message==='credentials_rejected'||e.message==='credentials_or_scope_rejected'?'authentication_rejected':e.message==='invalid_provider_response'?'invalid_response':e.message==='credential_context_unavailable'||e.message==='credential_changed'?'unverified_context':'provider_unavailable';
   result={p_lease:job.lease,p_result:reason==='provider_unavailable'?'retry':'attention',p_status:null,p_reason:reason};
  }
  // A failed database commit is not retried here; the lease will expire and recover.
  const committed=await finish(result);
  if(committed?.state==='reconciled')totals.reconciled++;
  else if(committed?.state==='attention')totals.attention++;
  else if(committed?.state==='pending_reconciliation')totals.retry++;
  else throw Error('reconciliation_commit_unconfirmed');
 }
 return totals;
}
