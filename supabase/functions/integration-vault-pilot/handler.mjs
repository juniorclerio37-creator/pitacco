import {sealCredentials,openCredentials} from '../_shared/integration-credential-crypto.mjs';
import {validatePartnerCredentialFields,probePartnerSandbox} from '../_shared/integration-partner-credential-probe.mjs';
import {probe99Entrega} from '../_shared/integration-99entrega-auth.mjs';
import {probeMercadoPagoToken} from '../_shared/mercado-pago-security.mjs';
const originAllowed='https://admin.pitacco.com.br';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
async function readBounded(request){
 const reader=request.body?.getReader();if(!reader)throw Error('invalid_body');
 const decoder=new TextDecoder('utf-8',{fatal:true});let total=0,raw='';
 try{while(true){const {done,value}=await reader.read();if(done)break;total+=value.length;if(total>8192)throw Error('invalid_body');raw+=decoder.decode(value,{stream:true})}return JSON.parse(raw+decoder.decode())}
 finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
}
export function createIntegrationVaultPilot({supabaseUrl,publicKey,serviceKey,keyId,masterKey,ifoodProductionId,ifoodDistributedId,ifoodDistributedConfigured=false,fetcher=fetch}){
 const validConfig=typeof supabaseUrl==='string'&&!!publicKey&&!!serviceKey&&/^[a-zA-Z0-9_-]{1,64}$/.test(keyId||'')&&masterKey instanceof Uint8Array&&masterKey.length===32;
 async function rpc(name,body,authorization,key){
  return fetcher(new URL('/rest/v1/rpc/'+name,supabaseUrl),{method:'POST',headers:{authorization,apikey:key,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 }
 return async request=>{
  const origin=request.headers.get('origin');
  const headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(origin===originAllowed){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(origin&&origin!==originAllowed)return reply(403,{error:'Origem não autorizada.'});
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(request.method!=='POST')return reply(405,{error:'Método indisponível.'});
  if(!validConfig)return reply(503,{error:'Cofre indisponível.'});
  const auth=request.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]+$/.test(auth)||auth==='Bearer '+serviceKey)return reply(401,{error:'Sessão administrativa necessária.'});
  let input;
  try{input=await readBounded(request)}catch{return reply(400,{error:'Solicitação inválida.'})}
  if(input?.action==='save_mercado_pago_platform'){
   const {environment,expected_revision,fields}=input;
   const keys=['client_id','client_secret','public_key','access_token','webhook_secret'];
   if(Object.keys(input).sort().join(',')!=='action,environment,expected_revision,fields'||!['sandbox','production'].includes(environment)||!Number.isSafeInteger(expected_revision)||expected_revision<0||!fields||Object.getPrototypeOf(fields)!==Object.prototype||Object.keys(fields).length!==keys.length||keys.some(k=>typeof fields[k]!=='string'||!fields[k].length||fields[k].length>1024||/\s/.test(fields[k]))||!/^\d{1,30}$/.test(fields.client_id)||!(environment==='sandbox'?fields.public_key.startsWith('TEST-'):fields.public_key.startsWith('APP_USR-')))return reply(400,{error:'Confira as credenciais e o ambiente.'});
   try{
    const response=await rpc('pitacco_mercado_pago_vault_claim',{p_environment:environment,p_expected_revision:expected_revision},auth,publicKey);
    if(!response.ok)return reply(403,{error:'Autorização indisponível. Confirme o segundo fator e atualize.'});
    const claim=await response.json();
    if(!uuid.test(claim?.claim||'')||claim.environment!==environment||claim.revision!==expected_revision+1)return reply(503,{error:'Autorização indisponível.'});
    let probe;try{probe=await probeMercadoPagoToken(fields.access_token,{fetcher})}catch{return reply(422,{error:'Access Token não confirmado pelo Mercado Pago. Confira a credencial e tente novamente.'})}
    const envelope=await sealCredentials(fields,{provider:'mercado-pago',environment,storeId:null,revision:claim.revision},keyId,masterKey);
    const committed=await rpc('pitacco_mercado_pago_vault_commit',{p_claim:claim.claim,p_key_id:envelope.key_id,p_iv:envelope.iv,p_ciphertext:envelope.ciphertext},'Bearer '+serviceKey,serviceKey);
    if(!committed.ok)return reply(409,{error:'Gravação não confirmada. Atualize a situação.'});
    const result=await committed.json();
    if(result?.configured!==true||result.environment!==environment||result.revision!==claim.revision)return reply(503,{error:'Gravação não confirmada.'});
    return reply(200,{configured:true,environment,revision:claim.revision,...probe});
   }catch{return reply(503,{error:'Cofre temporariamente indisponível.'})}
   finally{for(const k of keys)fields[k]=''}
  }
  if(['save_partner_sandbox','retest_partner_sandbox'].includes(input?.action)){
   const {provider,expected_revision,fields}=input,save=input.action==='save_partner_sandbox';
   if(!['uber-direct','lalamove','ifood-shipping'].includes(provider)||!Number.isSafeInteger(expected_revision)||expected_revision<(save?0:1)||Object.keys(input).some(k=>!['action','provider','expected_revision',...(save?['fields']:[])].includes(k))||(save&&!validatePartnerCredentialFields(provider,fields)))return reply(400,{error:'Confira os campos de homologação.'});
   try{
    const response=await rpc('pitacco_partner_vault_claim',{p_provider:provider,p_revision:expected_revision,p_action:save?'save':'retest'},auth,publicKey);
    if(!response.ok)return reply(403,{error:'Autorização indisponível. Confirme o segundo fator e atualize.'});
    const claim=await response.json();
    if(!uuid.test(claim?.claim||'')||claim.provider!==provider||claim.revision!==expected_revision+(save?1:0))return reply(503,{error:'Autorização indisponível.'});
    const context={provider,environment:'sandbox',storeId:null,revision:claim.revision};
    let credentials=fields;
    if(!save){
     const read=await rpc('pitacco_partner_vault_retest_read',{p_claim:claim.claim,p_provider:provider},'Bearer '+serviceKey,serviceKey);
     if(!read.ok)return reply(409,{error:'Credencial indisponível.'});
     const envelope=await read.json();
     if(envelope?.revision!==claim.revision||envelope.key_id!==keyId)return reply(409,{error:'Revisão ou chave indisponível.'});
     credentials=await openCredentials(envelope,context,async()=>masterKey);
    }
    if(provider==='ifood-shipping'){
     // This is a staged credential only. A successful OAuth probe does not
     // prove test environment; do not accept known commercial application IDs.
     if(!uuid.test(ifoodProductionId||'')||Boolean(ifoodDistributedId)!==ifoodDistributedConfigured||(ifoodDistributedId&&!uuid.test(ifoodDistributedId)))return reply(503,{error:'Identidade comercial não configurada para comparação segura.'});
     if([ifoodProductionId,ifoodDistributedId].filter(Boolean).some(id=>id.toLowerCase()===credentials.client_id.toLowerCase()))return reply(400,{error:'Aplicativo comercial não permitido no cofre de homologação.'});
    }
    let probe;try{probe=await probePartnerSandbox(provider,credentials,{fetcher})}catch{return reply(422,{error:'Autenticação não confirmada pelo parceiro.'})}
    if(save){
     const envelope=await sealCredentials(credentials,context,keyId,masterKey);
     const committed=await rpc('pitacco_partner_vault_commit',{p_claim:claim.claim,p_provider:provider,p_key_id:envelope.key_id,p_iv:envelope.iv,p_ciphertext:envelope.ciphertext},'Bearer '+serviceKey,serviceKey);
     if(!committed.ok)return reply(409,{error:'Gravação não confirmada. Atualize a situação.'});
     const result=await committed.json();
     if(result?.configured!==true||result.revision!==claim.revision||result.provider!==provider)return reply(503,{error:'Gravação não confirmada.'});
    }
    return reply(200,{configured:true,provider,revision:claim.revision,...probe});
   }catch{return reply(503,{error:'Cofre temporariamente indisponível.'})}
  }
  if(['save_99entrega_store_sandbox','retest_99entrega_store_sandbox'].includes(input?.action)){
   const save=input.action==='save_99entrega_store_sandbox',store=input.store_id,rev=input.expected_revision;
   const keys=save?'action,client_id,client_secret,expected_revision,store_id':'action,expected_revision,store_id';
   if(Object.keys(input).sort().join(',')!==keys||typeof store!=='string'||!uuid.test(store)||!Number.isSafeInteger(rev)||rev<(save?0:1)||(save&&(typeof input.client_id!=='string'||!input.client_id.length||input.client_id.length>512||typeof input.client_secret!=='string'||!input.client_secret.length||input.client_secret.length>2048)))return reply(400,{error:'Confira a loja, revisão e credenciais.'});
   let fields;
   try{
    const response=await rpc('pitacco_99entrega_store_vault_claim',{p_store:store,p_expected_revision:rev,p_action:save?'save':'retest'},auth,publicKey);
    if(!response.ok)return reply(403,{error:'Autorização da loja indisponível.'});
    const claim=await response.json();
    if(!uuid.test(claim?.claim||'')||claim.store_id!==store||claim.revision!==rev+(save?1:0))return reply(503,{error:'Autorização indisponível.'});
    const context={provider:'99entrega',environment:'sandbox',storeId:store,revision:claim.revision};
    if(save)fields={client_id:input.client_id,client_secret:input.client_secret};
    else{
     const read=await rpc('pitacco_99entrega_vault_retest_read',{p_claim:claim.claim},'Bearer '+serviceKey,serviceKey);
     if(!read.ok)return reply(409,{error:'Credencial indisponível.'});
     const envelope=await read.json();
     if(envelope?.store_id!==store||envelope.revision!==claim.revision||envelope.key_id!==keyId)return reply(409,{error:'Escopo da credencial divergente.'});
     fields=await openCredentials(envelope,context,async()=>masterKey);
    }
    let probe;try{probe=await probe99Entrega(fields,{fetcher})}catch{return reply(422,{error:'Autenticação não confirmada.'})}
    if(save){
     const e=await sealCredentials(fields,context,keyId,masterKey);
     const committed=await rpc('pitacco_99entrega_vault_commit',{p_claim:claim.claim,p_key_id:e.key_id,p_iv:e.iv,p_ciphertext:e.ciphertext},'Bearer '+serviceKey,serviceKey);
     if(!committed.ok)return reply(409,{error:'Gravação não confirmada.'});
     const d=await committed.json();if(d?.configured!==true||d.revision!==claim.revision||d.store_id!==store)return reply(503,{error:'Gravação não confirmada.'});
    }
    return reply(200,{configured:true,store_id:store,revision:claim.revision,authenticated:true,scope:probe.scope,expires_at:probe.expires_at,environment_verified:false,homologated:false});
   }catch{return reply(503,{error:'Cofre indisponível.'})}
   finally{if(fields){fields.client_id='';fields.client_secret=''}if(save){input.client_id='';input.client_secret=''}}
  }
  if(input?.action==='retest_99entrega_sandbox'){
   if(Object.keys(input).some(k=>!['action','expected_revision'].includes(k))||!Number.isSafeInteger(input.expected_revision)||input.expected_revision<1)return reply(400,{error:'Revisão inválida.'});
   try{
    const claimResponse=await rpc('pitacco_99entrega_vault_retest_claim',{p_expected_revision:input.expected_revision},auth,publicKey);
    if(!claimResponse.ok)return reply(403,{error:'Autorização indisponível. Confirme o segundo fator e aguarde antes de tentar novamente.'});
    const claim=await claimResponse.json();
    if(!uuid.test(claim?.claim||'')||claim.revision!==input.expected_revision)return reply(503,{error:'Autorização indisponível.'});
    const read=await rpc('pitacco_99entrega_vault_retest_read',{p_claim:claim.claim},'Bearer '+serviceKey,serviceKey);
    if(!read.ok)return reply(409,{error:'Credencial indisponível. Atualize a situação.'});
    const envelope=await read.json();
    if(envelope?.revision!==claim.revision||envelope.key_id!==keyId)return reply(409,{error:'Revisão ou chave de criptografia indisponível.'});
    const fields=await openCredentials(envelope,{provider:'99entrega',environment:'sandbox',storeId:null,revision:claim.revision},async()=>masterKey);
    let probe;
    try{probe=await probe99Entrega(fields,{fetcher})}catch{return reply(422,{error:'Não foi possível validar a autenticação na 99Entrega.'})}
    return reply(200,{configured:true,revision:claim.revision,authenticated:true,scope:probe.scope,expires_at:probe.expires_at,environment_verified:false,homologated:false});
   }catch{return reply(503,{error:'Teste de conexão indisponível.'})}
  }
  if(!input||Object.getPrototypeOf(input)!==Object.prototype||Object.keys(input).some(k=>!['action','expected_revision','client_id','client_secret'].includes(k))||input.action!=='save_99entrega_sandbox'||!Number.isSafeInteger(input.expected_revision)||input.expected_revision<0||typeof input.client_id!=='string'||!input.client_id.length||input.client_id.length>512||typeof input.client_secret!=='string'||!input.client_secret.length||input.client_secret.length>2048)return reply(400,{error:'Confira as credenciais e a revisão.'});
  try{
   // PostgREST validates the original signed JWT; the RPC independently checks owner,
   // AAL2 and live session. No external request before successful authorization.
   const claimResponse=await rpc('pitacco_99entrega_vault_claim',{p_expected_revision:input.expected_revision},auth,publicKey);
   if(!claimResponse.ok)return reply(403,{error:'Autorização indisponível. Confirme o segundo fator e atualize a situação.'});
   const claim=await claimResponse.json();
   if(!uuid.test(claim?.claim||'')||claim.revision!==input.expected_revision+1)return reply(503,{error:'Autorização indisponível.'});
   const fields={client_id:input.client_id,client_secret:input.client_secret};
   let probe;
   try{probe=await probe99Entrega(fields,{fetcher})}catch{return reply(422,{error:'Não foi possível validar a autenticação na 99Entrega. Confira as credenciais ou tente novamente.'})}
   const envelope=await sealCredentials(fields,{provider:'99entrega',environment:'sandbox',storeId:null,revision:claim.revision},keyId,masterKey);
   const committed=await rpc('pitacco_99entrega_vault_commit',{p_claim:claim.claim,p_key_id:envelope.key_id,p_iv:envelope.iv,p_ciphertext:envelope.ciphertext},'Bearer '+serviceKey,serviceKey);
   if(!committed.ok)return reply(409,{error:'Não foi possível gravar. Atualize a situação antes de tentar novamente.'});
   const result=await committed.json();
   if(result?.configured!==true||result.revision!==claim.revision)return reply(503,{error:'Gravação não confirmada. Atualize a situação.'});
   return reply(200,{configured:true,revision:result.revision,authenticated:true,scope:probe.scope,expires_at:probe.expires_at,environment_verified:false,homologated:false});
  }catch{return reply(503,{error:'Cofre temporariamente indisponível. Atualize a situação.'})}
 };
}
