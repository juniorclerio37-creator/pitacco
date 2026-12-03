// Bootstrap routes only; no provider payload is accepted before a verifier exists.
const providers=new Set(['99food','99entrega','uber-direct','lalamove','mercado-pago','pagbank','asaas']);
export const bootstrapOrigin='https://pitacco.com.br';
export function bootstrapUrl(provider,environment){
 if(!providers.has(provider)||!['sandbox','production'].includes(environment))return null;
 return bootstrapOrigin+'/api/integrations/webhooks/'+provider+'/'+environment;
}
export function handleIntegrationBootstrap(request){
 const url=new URL(request.url);
 if(url.hostname!=='pitacco.com.br'||!url.pathname.startsWith('/api/integrations/webhooks/'))return null;
 const headers={'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Vary':'Origin'};
 if(request.headers.get('Origin')==='https://admin.pitacco.com.br')headers['Access-Control-Allow-Origin']='https://admin.pitacco.com.br';
 const respond=(status,data,extra={})=>new Response(request.method==='HEAD'?null:JSON.stringify(data),{status,headers:{...headers,...extra}});
 const match=/^\/api\/integrations\/webhooks\/([a-z0-9-]+)\/(sandbox|production)$/.exec(url.pathname);
 if(url.protocol!=='https:'||!match||!providers.has(match[1])||url.search)return respond(404,{error:'not_found'});
 const [,provider,environment]=match;
 if(request.method==='GET'||request.method==='HEAD')return respond(200,{protocol:'pitacco-webhook-bootstrap-v1',provider,environment,reachable:true,accepts_events:false,provider_verified:false});
 // No body read, no logging, no upstream call, no acknowledgement of business events.
 if(request.method==='POST')return respond(503,{error:'provider_verifier_not_configured'},{'Retry-After':'3600'});
 return respond(405,{error:'method_not_allowed'},{Allow:'GET, HEAD, POST'});
}
