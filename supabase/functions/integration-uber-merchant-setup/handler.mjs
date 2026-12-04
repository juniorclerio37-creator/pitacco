import {sealCredentials} from '../_shared/integration-credential-crypto.mjs';
import {requestUberMerchantToken,uberClientFingerprint} from '../_shared/integration-uber-merchant-token.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const safe=(v,max)=>typeof v==='string'&&v.length>0&&v.length<=max&&!/\s|[\u0000-\u001f\u007f]/.test(v);
async function boundedJson(request,limit){
 const reader=request.body?.getReader();if(!reader)throw Error('invalid_body');
 let size=0,raw='';const d=new TextDecoder('utf-8',{fatal:true});
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>limit)throw Error('invalid_body');raw+=d.decode(value,{stream:true})}return JSON.parse(raw+d.decode())}finally{void reader.cancel().catch(()=>{});reader.releaseLock()}
}
export function createUberMerchantSetup({enabled,claim,begin,commit,keyId,masterKey,fetcher=fetch,now=Date.now}){
 return async req=>{
  const origin=req.headers.get('origin'),headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin)){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(origin&&!['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin))return reply(403,{error:'Origem não autorizada.'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,{error:'Método indisponível.'});
  if(!enabled||!(masterKey instanceof Uint8Array)||masterKey.length!==32)return reply(503,{error:'Configuração indisponível.'});
  const auth=req.headers.get('authorization');if(!auth||!/^Bearer [^\s]+$/.test(auth))return reply(401,{error:'Sessão necessária.'});
  let input;try{input=await boundedJson(req,8192)}catch{return reply(400,{error:'Solicitação inválida.'})}
  const fields=input?.fields;
  if(!input||Object.keys(input).some(k=>!['store_id','environment','confirmed','fields'].includes(k))||!uuid.test(input.store_id||'')||!['sandbox','production'].includes(input.environment)||input.confirmed!==true||!fields||Object.keys(fields).length!==4||!uuid.test(fields.customer_id||'')||!safe(fields.client_id,512)||!safe(fields.client_secret,2048)||!safe(fields.webhook_signing_key,2048))return reply(400,{error:'Confira as credenciais, o ambiente e a autorização.'});
  if(origin==='https://admin.pitacco.com.br'&&input.environment!=='sandbox')return reply(403,{error:'Control Center restrito ao ambiente de teste nesta ferramenta.'});
  const s={provider:'uber-direct',storeId:input.store_id,environment:input.environment,revision:1};
  try{
   const c=await claim({p_store:s.storeId,p_environment:s.environment},auth);
   if(!uuid.test(c?.claim||'')||c.store_id!==s.storeId||c.environment!==s.environment||c.revision!==1)return reply(403,{error:'Autorização não confirmada.'});
   const fingerprint=await uberClientFingerprint(fields.client_id);
   const b=await begin({p_claim:c.claim,p_store:s.storeId,p_environment:s.environment,p_customer:fields.customer_id,p_fingerprint:fingerprint});
   if(b?.authorized!==true||b.claim!==c.claim||b.store_id!==s.storeId||b.environment!==s.environment||b.revision!==1)return reply(429,{error:'Não foi possível iniciar a verificação. Consulte a situação antes de tentar novamente.'});
   const token=await requestUberMerchantToken(fields,{fetcher,now});
   // Read-only List Deliveries confirms the application's access to the specified Customer ID.
   // No addresses, delivery contents or response body are stored; no real delivery is created.
   const response=await fetcher('https://api.uber.com/v1/customers/'+fields.customer_id+'/deliveries?limit=1',{method:'GET',headers:{Authorization:'Bearer '+token.accessToken,Accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)});
   if(!response.ok){void response.body?.cancel().catch(()=>{});return reply(422,{error:'A Uber não confirmou o acesso a esta conta.'})}
   const data=await boundedJson(response,262144);
   if(!Array.isArray(data?.data)||data.data.length>1)return reply(422,{error:'Acesso à conta não confirmado.'});
   // An empty list proves neither sandbox nor production. Reject explicit mismatch.
   if(data.data.some(d=>typeof d?.live_mode==='boolean'&&d.live_mode!==(s.environment==='production')))return reply(422,{error:'As credenciais não correspondem ao ambiente escolhido.'});
   const credential=await sealCredentials(fields,s,keyId,masterKey);
   const cached=await sealCredentials({token_kind:'uber_direct_oauth_v1',token_id:c.claim,expires_at:String(token.expiresAt),access_token:token.accessToken},s,keyId,masterKey);
   const result=await commit({p_claim:c.claim,p_store:s.storeId,p_environment:s.environment,p_customer:fields.customer_id,p_fingerprint:fingerprint,p_key_id:credential.key_id,p_iv:credential.iv,p_ciphertext:credential.ciphertext,p_token_iv:cached.iv,p_token_ciphertext:cached.ciphertext,p_expires_ms:token.expiresAt});
   if(result?.configured!==true||result.revision!==1||result.account_verified!==true||result.dispatch_enabled!==false)return reply(503,{error:'Gravação não confirmada. Atualize a situação.'});
   return reply(200,{configured:true,revision:1,environment:s.environment,account_verified:true,environment_verified:false,webhook_verified:false,dispatch_enabled:false});
  }catch{return reply(503,{error:'Configuração não confirmada. Confira a situação antes de tentar novamente.'})}
  finally{fields.client_id='';fields.client_secret='';fields.webhook_signing_key=''}
 };
}
