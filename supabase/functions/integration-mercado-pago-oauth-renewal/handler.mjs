// Like the refund tick, accept only a genuinely empty body through proxies.
async function emptyBody(req){
 const length=req.headers.get('content-length');
 if(length!==null&&length!=='0')return false;
 if(req.body===null)return true;
 const reader=req.body.getReader();
 let timer;
 try{
  const timeout=new Promise(resolve=>{timer=setTimeout(()=>resolve(false),2000)});
  const inspect=async()=>{
   for(let i=0;i<32;i++){
    const {done,value}=await reader.read();
    if(done)return true;
    if(value.byteLength!==0)return false;
   }
   return false;
  };
  return await Promise.race([inspect(),timeout]);
 }catch{return false}
 finally{
  clearTimeout(timer);
  void reader.cancel().catch(()=>{});
 }
}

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
  if(!(await emptyBody(req)))return reply(400,{state:'body_not_allowed'});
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
