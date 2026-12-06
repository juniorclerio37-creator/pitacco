const path='/api/checkout/mercado-pago';
const hosts=new Set(['https://pitacco.com.br','https://www.pitacco.com.br']);
const target='https://api.pitacco.com.br/functions/v1/integration-mercado-pago-commercial-checkout';
const maxBytes=32768;
export function handleCommercialPixCheckout(request,env={},fetcher=fetch){
 const url=new URL(request.url);
 if(url.pathname!==path)return null;
 return relay(request,url,env,fetcher);
}
async function relay(request,url,env,fetcher){
 const reply=(status,data,extra={})=>Response.json(data,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff',...extra}});
 if(!hosts.has(url.origin)||url.search)return reply(404,{error:'not_found'});
 if(request.method!=='POST')return reply(405,{error:'method_not_allowed'},{Allow:'POST'});
 if(request.headers.get('origin')!==url.origin)return reply(403,{error:'forbidden'});
 const key=env.PITACCO_MP_COMMERCIAL_CHECKOUT_RELAY_KEY;
 if(env.PITACCO_MP_COMMERCIAL_CHECKOUT_RELAY_ENABLED!=='true'||typeof key!=='string'||!/^[A-Za-z0-9_-]{43,128}$/.test(key)||typeof env.MP_CHECKOUT_LIMIT?.limit!=='function'||typeof env.MP_CREATE_LIMIT?.limit!=='function')return reply(503,{error:'checkout_unavailable'});
 const ip=request.headers.get('cf-connecting-ip');
 if(!ip||ip.length>64||!/^[0-9a-f:.]+$/i.test(ip))return reply(403,{error:'forbidden'});
 if(!/^application\/json(?:;|$)/i.test(request.headers.get('content-type')||''))return reply(415,{error:'invalid_content_type'});
 const declared=request.headers.get('content-length');
 if(declared!==null&&(!/^\d+$/.test(declared)||Number(declared)>maxBytes))return reply(413,{error:'payload_too_large'});
 try{
  if((await env.MP_CHECKOUT_LIMIT.limit({key:ip})).success!==true)return reply(429,{error:'rate_limited'},{'Retry-After':'60'});
  const reader=request.body?.getReader();if(!reader)return reply(400,{error:'invalid_request'});
  let size=0;const chunks=[];
  try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>maxBytes){await reader.cancel();return reply(413,{error:'payload_too_large'})}chunks.push(value)}}finally{reader.releaseLock()}
  const bytes=new Uint8Array(size);let offset=0;for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length}
  let data;try{data=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes))}catch{return reply(400,{error:'invalid_request'})}
  if(!data||!['create','status','recover'].includes(data.action))return reply(400,{error:'invalid_request'});
  if(data.action==='create'){
   if(env.PITACCO_MP_COMMERCIAL_PIX_ENABLED!=='true')return reply(503,{error:'commercial_pix_disabled'});
   if((await env.MP_CREATE_LIMIT.limit({key:ip})).success!==true)return reply(429,{error:'rate_limited'},{'Retry-After':'60'});
  }
  const upstream=await fetcher(target,{method:'POST',headers:{'content-type':'application/json','x-pitacco-checkout-relay-key':key,'accept':'application/json','user-agent':'Pitacco-Webhook/1.0'},body:bytes,redirect:'manual',signal:AbortSignal.timeout(45000)});
  if(!upstream.headers.get('content-type')?.includes('application/json')||![200,400,409,413,415,503].includes(upstream.status))return reply(503,{error:'checkout_unavailable'});
  if(upstream.status!==200)return reply(upstream.status,{error:'checkout_unconfirmed'});
  return reply(200,await upstream.json());
 }catch{return reply(503,{error:'checkout_unavailable'})}
}
