// Internal scheduler entrypoint. Only one sandbox reconciliation per request.
// Never expose service-role credentials or account data in the response.
export function createReconciliationTick({enabled,schedulerKey,reconcileOne}){
 const enc=new TextEncoder();
 const key=typeof schedulerKey==='string'&&/^[A-Za-z0-9_-]{43,128}$/.test(schedulerKey)?enc.encode(schedulerKey):null;
 return async req=>{
  const reply=(status,state)=>Response.json({state},{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(!enabled||!key||typeof reconcileOne!=='function')return reply(503,'disabled');
  if(req.method!=='POST')return reply(405,'method_not_allowed');
  if(new URL(req.url).search)return reply(400,'invalid_request');
  const supplied=enc.encode(req.headers.get('x-pitacco-reconcile-key')||'');
  if(supplied.length!==key.length)return reply(403,'forbidden');
  let diff=0;for(let i=0;i<key.length;i++)diff|=key[i]^supplied[i];
  if(diff!==0)return reply(403,'forbidden');
  if(req.body!==null){void req.body.cancel().catch(()=>{});return reply(400,'body_not_allowed')}
  try{
   const result=await reconcileOne();
   if(!['idle','reconciled','deferred','lease_lost'].includes(result?.state))return reply(503,'unconfirmed');
   return reply(200,result.state);
  }catch{return reply(503,'unconfirmed')}
 };
}
