// Bootstrap routes only; no provider payload is accepted before a verifier exists.
const receiverIdPattern=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const providers=new Set(['99food','99entrega','uber-direct','lalamove','mercado-pago','pagbank','asaas']);
export const bootstrapOrigin='https://pitacco.com.br';
export function bootstrapUrl(provider,environment){
 if(!providers.has(provider)||!['sandbox','production'].includes(environment))return null;
 return bootstrapOrigin+'/api/integrations/webhooks/'+provider+'/'+environment;
}
// Only this dedicated server-side configuration can route signed test events.
// Never use the storefront's legacy database URL or the incoming Host header.
function relayTarget(env,provider,merchant=null){
 if(!['uber-direct','lalamove'].includes(provider)||env?.PITACCO_PARTNER_WEBHOOK_RELAY_ENABLED!=='true'||typeof env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY!=='string'||!/^[A-Za-z0-9_-]{43,128}$/.test(env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY))return null;
 try{const origin=new URL(env.PITACCO_PARTNER_WEBHOOK_ORIGIN);if(origin.protocol!=='https:'||origin.username||origin.password||origin.port||origin.pathname!=='/'||origin.search||origin.hash||!origin.hostname.endsWith('.pitacco.com.br')||['app.pitacco.com.br','admin.pitacco.com.br','www.pitacco.com.br'].includes(origin.hostname))return null;
 if(merchant){
  const routes={'lalamove':['PITACCO_LALAMOVE_MERCHANT_WEBHOOK_RELAY_ENABLED','integration-lalamove-merchant-webhook'],'uber-direct':['PITACCO_UBER_MERCHANT_WEBHOOK_RELAY_ENABLED','integration-uber-merchant-webhook']};
  const route=routes[provider];
  if(!route||env[route[0]]!=='true'||merchant.environment!=='sandbox'||!receiverIdPattern.test(merchant.receiverId))return null;
  return new URL('/functions/v1/'+route[1]+'/'+merchant.environment+'/'+merchant.receiverId,origin).href;
 }
 return new URL('/functions/v1/integration-partner-webhook/'+provider+'/sandbox',origin).href;
 }catch{return null}
}
async function forward(request,env,provider,respond,fetcher,merchant=null){
 const target=relayTarget(env,provider,merchant);
 if(!target)return respond(503,{error:'provider_verifier_not_configured'},{'Retry-After':'3600'});
 const headers={'x-pitacco-relay-key':env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY};
 let body;
 if(request.method==='POST'){
  const reader=request.body?.getReader(),chunks=[];let size=0;
  if(reader){try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>65536)return respond(413,{error:'payload_too_large'});chunks.push(value)}body=new Uint8Array(size);let off=0;for(const chunk of chunks){body.set(chunk,off);off+=chunk.length}}catch{return respond(400,{error:'invalid_body'})}finally{void reader.cancel().catch(()=>{});reader.releaseLock()}}
  for(const h of ['content-type','x-uber-signature','x-postmates-signature']){const v=request.headers.get(h);if(v)headers[h]=v}
 }
 try{
  const r=await fetcher(target,{method:request.method,headers,body,redirect:'error',signal:AbortSignal.timeout(12000)});
  if(request.method!=='POST'){
   const d=await r.json();
   const ready=r.ok&&d?.protocol==='pitacco-partner-receiver-v1'&&d.provider===provider&&d.environment==='sandbox'&&d.ready===true;
   return respond(200,{protocol:'pitacco-webhook-bootstrap-v1',provider,environment:'sandbox',reachable:true,accepts_events:ready,provider_verified:false});
  }
  // No upstream body or sensitive metadata is forwarded to the caller.
  if(r.status===200)return new Response(null,{status:200,headers:{'Cache-Control':'no-store'}});
  return respond([400,401,413,415].includes(r.status)?r.status:503,{error:'event_not_acknowledged'});
 }catch{return respond(503,{error:'receiver_unavailable'})}
}
// Isolated Mercado Pago relays; production requires its own explicit flag. No body is needed for signature receipt.
async function forwardMercadoPago(request,env,respond,fetcher,environment){
 const flag=environment==='sandbox'?'PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED':environment==='production'?'PITACCO_MP_WEBHOOK_PRODUCTION_RELAY_ENABLED':null;
 if(!flag||env?.[flag]!=='true'||typeof env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY!=='string'||!/^[A-Za-z0-9_-]{43,128}$/.test(env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY))return null;
 try{
  const origin=new URL(env.PITACCO_PARTNER_WEBHOOK_ORIGIN);
  if(origin.origin!=='https://api.pitacco.com.br'||origin.pathname!=='/'||origin.search||origin.hash||origin.username||origin.password)return null;
  const incoming=new URL(request.url),target=new URL(environment==='production'?'/functions/v1/integration-mercado-pago-production-webhook/production':'/functions/v1/integration-mercado-pago-webhook/sandbox',origin);
  const headers={'x-pitacco-relay-key':env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY,'user-agent':'Pitacco-Webhook/1.0','accept':'application/json'};
  if(request.method==='POST'){
   if(incoming.searchParams.getAll('type').length!==1||incoming.searchParams.get('type')!=='payment'||incoming.searchParams.getAll('data.id').length!==1||!/^\d{1,30}$/.test(incoming.searchParams.get('data.id')||'')||[...incoming.searchParams.keys()].some(k=>!['type','data.id'].includes(k)))return respond(400,{error:'unsupported_notification'});
   target.search=incoming.search;
   // Preserve the provider's signed ID independently of Envoy's tracing ID.
   // Construct this header from the original request; never trust a supplied internal header.
   for(const [source,destination] of [['x-signature','x-signature'],['x-request-id','x-pitacco-mp-request-id']]){const v=request.headers.get(source);if(v&&v.length>512)return respond(401,{error:'invalid_signature'});if(v)headers[destination]=v}
  }else if(incoming.search)return respond(404,{error:'not_found'});
  const upstream=await fetcher(target.href,{method:request.method,headers,redirect:'manual',signal:AbortSignal.timeout(12000)});
  // Explicitly refuse redirects without relying on a Worker compatibility flag.
  if(upstream.status>=300&&upstream.status<400)return respond(503,{error:'receiver_redirect_refused'});
  // Do not parse a gateway HTML/plain-text denial as a receiver response.
  if(!upstream.headers.get('content-type')?.includes('application/json'))return respond(503,{error:'receiver_gateway_response',upstream_status:upstream.status});
  const d=await upstream.json();
  if(request.method==='GET'&&(!upstream.ok||d?.protocol!=='pitacco-mp-receiver-v1'||d.environment!==environment))return respond(503,{error:'receiver_not_confirmed',upstream_status:upstream.status});
  if(request.method==='GET')return respond(200,{protocol:'pitacco-webhook-bootstrap-v1',provider:'mercado-pago',environment,reachable:true,accepts_events:upstream.ok&&d?.protocol==='pitacco-mp-receiver-v1'&&d.environment===environment&&d.ready===true,provider_verified:false});
  if(upstream.status===200&&d?.recorded===true)return new Response(null,{status:200,headers:{'Cache-Control':'no-store'}});
  return respond([400,401].includes(upstream.status)?upstream.status:503,{error:'event_not_acknowledged'});
 }catch{return respond(503,{error:'receiver_unavailable'})}
}
async function forward99FoodSandbox(request,env,respond,fetcher){
 const key=env.PITACCO_99FOOD_SANDBOX_RELAY_KEY;
 if(typeof key!=='string'||!/^[A-Za-z0-9_-]{43,128}$/.test(key))return respond(503,{errno:1,errmsg:'receiver_unavailable'});
 const headers={'x-pitacco-99food-relay-key':key,'user-agent':'Pitacco-Webhook/1.0','accept':'application/json'};
 let body;
 if(request.method==='POST'){
  const sig=request.headers.get('didi-header-sign');
  if(!sig||!/^[a-fA-F0-9]{32}$/.test(sig))return respond(401,{errno:1,errmsg:'invalid_signature'});
  const enc=request.headers.get('content-encoding');
  if(enc&&enc.toLowerCase()!=='identity')return respond(415,{errno:1,errmsg:'unsupported_encoding'});
  const reader=request.body?.getReader();if(!reader)return respond(400,{errno:1,errmsg:'invalid_body'});
  const chunks=[];let size=0;
  try{for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>1048576)return respond(413,{errno:1,errmsg:'payload_too_large'});chunks.push(value)}body=new Uint8Array(size);let off=0;for(const chunk of chunks){body.set(chunk,off);off+=chunk.length}}catch{return respond(400,{errno:1,errmsg:'invalid_body'})}finally{void reader.cancel().catch(()=>{});reader.releaseLock()}
  headers['didi-header-sign']=sig;headers['content-type']=request.headers.get('content-type')||'application/json';
 }
 try{
  const r=await fetcher('https://api.pitacco.com.br/functions/v1/integration-99food-sandbox-webhook/sandbox',{method:request.method==='HEAD'?'GET':request.method,headers,body,redirect:'manual',signal:AbortSignal.timeout(10000)});
  if(r.status>=300&&r.status<400)return respond(503,{errno:1,errmsg:'receiver_redirect_refused'});
  if(!r.headers.get('content-type')?.includes('application/json'))return respond(503,{errno:1,errmsg:'receiver_unavailable'});
  const d=await r.json();
  if(request.method!=='POST'){
   if(r.status!==200||d?.protocol!=='pitacco-99food-receiver-v1'||d.environment!=='sandbox'||typeof d.ready!=='boolean')return respond(503,{errno:1,errmsg:'receiver_not_confirmed'});
   return respond(200,{protocol:'pitacco-webhook-bootstrap-v1',provider:'99food',environment:'sandbox',reachable:true,accepts_events:d.ready,provider_verified:false});
  }
  if(r.status===200&&d?.errno===0&&d.errmsg==='ok')return respond(200,{errno:0,errmsg:'ok'});
  return respond([400,401,413,415].includes(r.status)?r.status:503,{errno:1,errmsg:'event_not_acknowledged'});
 }catch{return respond(503,{errno:1,errmsg:'receiver_unavailable'})}
}

export function handleIntegrationBootstrap(request,env={},fetcher=fetch){
 const url=new URL(request.url);
 if(url.hostname!=='pitacco.com.br'||!url.pathname.startsWith('/api/integrations/webhooks/'))return null;
 const headers={'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Vary':'Origin'};
 if(request.headers.get('Origin')==='https://admin.pitacco.com.br')headers['Access-Control-Allow-Origin']='https://admin.pitacco.com.br';
 const respond=(status,data,extra={})=>new Response(request.method==='HEAD'?null:JSON.stringify(data),{status,headers:{...headers,...extra}});
 // Merchant callbacks have no public account readiness or credential metadata.
 const merchantMatch=/^\/api\/integrations\/webhooks\/(lalamove|uber-direct)\/(sandbox|production)\/([0-9a-f-]{36})$/.exec(url.pathname);
 if(merchantMatch){
  const [,provider,environment,receiverId]=merchantMatch;
  if(url.protocol!=='https:'||url.search||!receiverIdPattern.test(receiverId))return respond(404,{error:'not_found'});
  if(request.method!=='POST')return respond(405,{error:'method_not_allowed'},{Allow:'POST'});
  // Production disabled until real account and registration validation.
  return forward(request,env,provider,respond,fetcher,{environment,receiverId});
 }
 const match=/^\/api\/integrations\/webhooks\/([a-z0-9-]+)\/(sandbox|production)$/.exec(url.pathname);
 if(url.protocol==='https:'&&match?.[1]==='mercado-pago'&&['GET','POST'].includes(request.method)&&env[match[2]==='sandbox'?'PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED':'PITACCO_MP_WEBHOOK_PRODUCTION_RELAY_ENABLED']==='true'){
  return forwardMercadoPago(request,env,respond,fetcher,match[2]).then(result=>result||respond(503,{error:'provider_verifier_not_configured'}));
 }
 if(url.protocol!=='https:'||!match||!providers.has(match[1])||url.search)return respond(404,{error:'not_found'});
 const [,provider,environment]=match;
 if(provider==='99food'&&environment==='sandbox'&&['GET','HEAD','POST'].includes(request.method))return forward99FoodSandbox(request,env,respond,fetcher);
 if(environment==='sandbox'&&relayTarget(env,provider)&&['GET','POST'].includes(request.method))return forward(request,env,provider,respond,fetcher);
 if(request.method==='GET'||request.method==='HEAD')return respond(200,{protocol:'pitacco-webhook-bootstrap-v1',provider,environment,reachable:true,accepts_events:false,provider_verified:false});
 // No body read, no logging, no upstream call, no acknowledgement of business events.
 if(request.method==='POST')return respond(503,{error:'provider_verifier_not_configured'},{'Retry-After':'3600'});
 return respond(405,{error:'method_not_allowed'},{Allow:'GET, HEAD, POST'});
}
