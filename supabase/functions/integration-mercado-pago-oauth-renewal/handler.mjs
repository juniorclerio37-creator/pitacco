// Private internal tick; no user-controlled store selection or credential output.
export function createRenewalTick({enabled=false,schedulerKey,renewOne}={}){
 const enc=new TextEncoder(),pattern=/^[A-Za-z0-9_-]{43,128}$/;
 const key=typeof schedulerKey==='string'&&pattern.test(schedulerKey)?enc.encode(schedulerKey):null;
 let running=false;
 return async req=>{
  const reply=(status,data)=>Response.json(data,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(!enabled||!key||typeof renewOne!=='function')return reply(503,{state:'disabled'});
  if(req.method!=='POST')return reply(405,{state:'method_not_allowed'});
  if(new URL(req.url).search)return reply(400,{state:'invalid_request'});
  const supplied=req.headers.get('x-pitacco-mp-renewal-key')||'';
  if(!pattern.test(supplied))return reply(403,{state:'forbidden'});
  const bytes=enc.encode(supplied);
  if(bytes.length!==key.length)return reply(403,{state:'forbidden'});
  let diff=0;for(let i=0;i<key.length;i++)diff|=key[i]^bytes[i];
  if(diff!==0)return reply(403,{state:'forbidden'});
  // Gateways may represent an empty POST as a non-null byte stream.
  // Reject actual bytes; never buffer an arbitrary body or trust Content-Length.
  if(req.body!==null){
   const reader=req.body.getReader();
   try{
    const declared=req.headers.get('content-length');
    if(declared!==null&&declared!=='0'){void reader.cancel().catch(()=>{});return reply(400,{state:'body_not_allowed'})}
    // Accept only EOF on the first read. Fail closed on unexpected chunks.
    const part=await reader.read();
    if(!part.done){void reader.cancel().catch(()=>{});return reply(400,{state:'body_not_allowed'})}
   }catch{return reply(400,{state:'body_not_allowed'})}
   finally{reader.releaseLock()}
  }
  if(running)return reply(409,{state:'busy'});
  running=true;
  try{
   const result=await renewOne();
   const fields=['selected','completed','skipped','review','unconfirmed'];
   if(fields.some(k=>!Number.isSafeInteger(result?.[k])||result[k]<0||result[k]>1)||result.selected!==result.completed+result.skipped+result.review+result.unconfirmed)return reply(503,{state:'unconfirmed'});
   const counts=Object.fromEntries(fields.map(k=>[k,result[k]]));
   return reply(result.unconfirmed?503:200,{state:result.unconfirmed?'unconfirmed':result.review?'review_required':result.completed?'renewed':'idle',...counts});
  }catch{return reply(503,{state:'unconfirmed'})}
  finally{running=false}
 };
}
