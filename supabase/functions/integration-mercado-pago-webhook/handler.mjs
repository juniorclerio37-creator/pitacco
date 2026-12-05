import {verifyMercadoPagoPaymentSignature} from '../_shared/mercado-pago-security.mjs';
// Only signed payment-candidate receipts; never infer status or trust the notification body.
export function createMercadoPagoSandboxReceiver({loadCredential,record,relayKey,enabled=false,now=()=>Date.now()}){
 const reply=(status,data)=>Response.json(data,{status,headers:{'cache-control':'no-store'}});
 return async request=>{
  const provided=request.headers.get('x-pitacco-relay-key')||'';
  if(typeof relayKey!=='string'||!/^[A-Za-z0-9_-]{43,128}$/.test(relayKey)||provided.length!==relayKey.length)return reply(403,{error:'forbidden'});
  let mismatch=0;for(let i=0;i<relayKey.length;i++)mismatch|=relayKey.charCodeAt(i)^provided.charCodeAt(i);
  if(mismatch)return reply(403,{error:'forbidden'});
  const url=new URL(request.url);
  if(!['/integration-mercado-pago-webhook/sandbox','/functions/v1/integration-mercado-pago-webhook/sandbox'].includes(url.pathname))return reply(404,{error:'not_found'});
  if(!enabled)return reply(503,{error:'disabled'});
  if(!['GET','POST'].includes(request.method))return reply(405,{error:'method_not_allowed'});
  try{
   if(request.method==='GET'){
    const c=await loadCredential();
    return reply(200,{protocol:'pitacco-mp-receiver-v1',environment:'sandbox',ready:!!(c?.secret&&Number.isSafeInteger(c.revision)&&c.revision>0)});
   }
   const q=url.searchParams;
   if(q.getAll('data.id').length!==1||q.getAll('type').length!==1||q.get('type')!=='payment'||[...q.keys()].some(k=>!['data.id','type'].includes(k)))return reply(400,{error:'unsupported_notification'});
   const dataId=q.get('data.id'),requestId=request.headers.get('x-request-id'),signature=request.headers.get('x-signature');
   const ts=signature?.split(',').map(s=>s.trim()).find(s=>/^ts=\d{10,13}$/.test(s))?.slice(3);
   if(!ts)return reply(401,{error:'invalid_signature'});
   const time=Number(ts)*(ts.length===10?1000:1);
   if(!Number.isSafeInteger(time)||time<now()-86400000||time>now()+300000)return reply(401,{error:'invalid_timestamp'});
   const c=await loadCredential();
   if(!c?.secret||!Number.isSafeInteger(c.revision)||c.revision<1)return reply(503,{error:'credential_unavailable'});
   if(!await verifyMercadoPagoPaymentSignature({dataId,requestId,signature,secret:c.secret}))return reply(401,{error:'invalid_signature'});
   const result=await record({p_revision:c.revision,p_payment_id:dataId,p_request_id:requestId,p_timestamp:ts});
   if(result?.recorded!==true)return reply(503,{error:'receipt_not_persisted'});
   return reply(200,{recorded:true});
  }catch{return reply(503,{error:'receiver_unavailable'})}
 };
}
