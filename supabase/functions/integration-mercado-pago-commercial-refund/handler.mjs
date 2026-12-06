const keyPattern=/^[A-Za-z0-9_-]{43,128}$/;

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
  if(new URL(req.url).search||req.body!==null)return reply(400,'invalid_request');
  try{return reply(200,await runOne())}
  catch{return reply(503,'unconfirmed')}
 };
}
