const providers=new Set(['asaas_production','asaas_sandbox','ifood_production','ifood_test','pagbank_production','pagbank_sandbox','mercadopago_production','mercadopago_test','99food_production','99food_sandbox']);
const origin='https://admin.pitacco.com.br';
export function createCandidateTest({url,serviceKey,fetcher=fetch}){
 return async req=>{
  const headers={'cache-control':'no-store, private','vary':'Origin, Authorization','access-control-allow-origin':origin,'access-control-allow-methods':'POST, OPTIONS','access-control-allow-headers':'authorization, apikey, content-type, x-client-info, x-supabase-api-version'};
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(req.headers.get('origin')!==origin)return reply(403,{error:'Origem inválida'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,{error:'Método inválido'});
  const bearer=req.headers.get('authorization')||'';
  if(!/^Bearer [^\s]+$/.test(bearer)||bearer==='Bearer '+serviceKey)return reply(401,{error:'Sessão necessária'});
  if(!url||!serviceKey)return reply(503,{error:'Serviço indisponível'});
  const rpc=(name,body,auth)=>fetcher(new URL('/rest/v1/rpc/'+name,url),{method:'POST',redirect:'error',signal:AbortSignal.timeout(7000),headers:{apikey:serviceKey,authorization:auth,'content-type':'application/json'},body:JSON.stringify(body)});
  try{
   // Auth service validates token; status RPC checks owner + AAL2 in DB.
   const user=await fetcher(new URL('/auth/v1/user',url),{headers:{apikey:serviceKey,authorization:bearer},redirect:'error',signal:AbortSignal.timeout(7000)});
   if(!user.ok)return reply(401,{error:'Sessão inválida'});
   const gate=await rpc('pitacco_provider_candidate_status',{},bearer);
   if(!gate.ok)return reply(403,{error:'Acesso exclusivo do proprietário com 2FA'});
   const raw=await req.text();if(raw.length>1024)return reply(400,{error:'Dados inválidos'});
   let p;try{p=JSON.parse(raw)?.provider}catch{return reply(400,{error:'Dados inválidos'})}
   if(!providers.has(p))return reply(400,{error:'Integração inválida'});
   if(p.startsWith('99food_')||p==='pagbank_production')return reply(409,{error:'Teste depende da validação oficial do ambiente',authenticated:false,active:false});
   const stored=await rpc('pitacco_provider_candidate_read',{p_provider:p},'Bearer '+serviceKey);
   if(!stored.ok)return reply(503,{error:'Cofre indisponível'});
   const candidate=await stored.json();const c=candidate?.credentials;
   if(!c)return reply(409,{error:'Salve uma credencial primeiro'});
   let ok=false;
   if(p.startsWith('asaas_')){
    const base=p==='asaas_production'?'https://api.asaas.com/v3':'https://api-sandbox.asaas.com/v3';
    const r=await fetcher(base+'/finance/balance',{headers:{access_token:c.api_key,accept:'application/json','user-agent':'Pitacco/1.0'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else if(p==='pagbank_sandbox'){
    const r=await fetcher('https://sandbox.api.pagseguro.com/oauth2/application/'+encodeURIComponent(c.client_id),{headers:{authorization:'Bearer '+c.api_token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else if(p.startsWith('mercadopago_')){
    const r=await fetcher('https://api.mercadopago.com/v1/payment_methods',{headers:{authorization:'Bearer '+c.access_token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else{
    const r=await fetcher('https://merchant-api.ifood.com.br/authentication/v1.0/oauth/token',{method:'POST',body:new URLSearchParams({grantType:'client_credentials',clientId:c.client_id,clientSecret:c.client_secret}),redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok&&typeof (await r.json()).accessToken==='string';
   }
   return reply(200,{provider:p,revision:candidate.revision,authenticated:ok,active:false,checked_at:new Date().toISOString()});
  }catch{return reply(503,{error:'Não foi possível testar a conexão'});}
 };
}
