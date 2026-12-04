const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const originAllowed='https://app.pitacco.com.br';
async function read(req){
 const reader=req.body?.getReader();if(!reader)throw Error('invalid_body');
 let size=0,raw='';const decoder=new TextDecoder('utf-8',{fatal:true});
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>2048)throw Error('invalid_body');raw+=decoder.decode(value,{stream:true})}return JSON.parse(raw+decoder.decode())}
 finally{void reader.cancel().catch(()=>{});reader.releaseLock()}
}
export function createMerchantQuoteHandler({enabled,authorize,run}={}){
 return async req=>{
  const origin=req.headers.get('origin'),headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(origin===originAllowed){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(origin&&origin!==originAllowed)return reply(403,{state:'forbidden'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,{state:'method_not_allowed'});
  if(enabled!==true||typeof authorize!=='function'||typeof run!=='function')return reply(503,{state:'disabled'});
  const auth=req.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]+$/.test(auth)||auth.length>8192)return reply(401,{state:'unauthorized'});
  let input;try{input=await read(req)}catch{return reply(400,{state:'invalid_request'})}
  if(!input||Object.keys(input).sort().join(',')!=='order_id,store_id'||!uuid(input.store_id)||!uuid(input.order_id))return reply(400,{state:'invalid_request'});
  let a;try{a=await authorize({p_store:input.store_id,p_order:input.order_id},auth)}catch{return reply(403,{state:'forbidden'})}
  if(a?.available===false)return reply(200,{state:a.reason==='own_priority'?'own_priority':'unavailable'});
  if(a?.available!==true||a.storeId!==input.store_id||a.orderId!==input.order_id||!uuid(a.actorId)||!uuid(a.sessionId))return reply(403,{state:'forbidden'});
  try{
   const result=await run({storeId:a.storeId,orderId:a.orderId,actorId:a.actorId,sessionId:a.sessionId});
   if(!Array.isArray(result?.quotes))return reply(503,{state:'unconfirmed'});
   // Read quotes separately through merchant-scoped RPC. Never expose raw data.
   return reply(200,{state:result.quotes.length?'updated':'no_offers'});
  }catch(e){return reply(e?.message==='quote_rate_limited'?429:503,{state:e?.message==='quote_rate_limited'?'rate_limited':'unconfirmed'})}
 };
}
