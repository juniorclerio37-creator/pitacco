const keyPattern=/^[A-Za-z0-9_-]{43,128}$/;

// A reverse proxy may represent a zero-byte POST as a non-null stream.
async function emptyBody(req){
 const length=req.headers.get('content-length');
 if(length!==null&&length!=='0')return false;
 if(req.body===null)return true;
 const reader=req.body.getReader();
 let timer;
 try{
  const timeout=new Promise(resolve=>{timer=setTimeout(()=>resolve(false),2000)});
  const inspect=async()=>{
   for(;;){
    const {done,value}=await reader.read();
    if(done)return true;
    if(value.byteLength!==0)return false;
   }
  };
  return await Promise.race([inspect(),timeout]);
 }catch{return false}
 finally{
  clearTimeout(timer);
  void reader.cancel().catch(()=>{});
 }
}

export function createRefundTick({enabled=false,schedulerKey,runOne}={}){
 const encoder=new TextEncoder();
 const key=keyPattern.test(schedulerKey??'')?encoder.encode(schedulerKey):null;
 return async req=>{
  const reply=(status,state)=>Response.json({state},{status,headers:{'cache-control':'no-store'}});
  if(!enabled||!key||typeof runOne!=='function')return reply(503,'disabled');
  if(req.method!=='POST')return reply(405,'method_not_allowed');
  const supplied=req.headers.get('x-pitacco-mp-refund-key')??'';
  if(!keyPattern.test(supplied)||supplied.length!==key.length)return reply(403,'forbidden');
  const bytes=encoder.encode(supplied);
  let diff=0;
  for(let i=0;i<key.length;i++)diff|=key[i]^bytes[i];
  if(diff!==0)return reply(403,'forbidden');
  if(new URL(req.url).search||!(await emptyBody(req)))return reply(400,'invalid_request');
  try{return reply(200,await runOne())}
  catch{return reply(503,'unconfirmed')}
 };
}
