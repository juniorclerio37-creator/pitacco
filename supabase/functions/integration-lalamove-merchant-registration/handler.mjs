import {registerMerchantLalamoveSandbox} from '../_shared/integration-lalamove-merchant-registration.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
export function createRegistrationHandler({enabled,claim,begin,finish,resolveKey,fetcher=fetch,now=Date.now}){
 return async req=>{
  const origin=req.headers.get('origin'),headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin)){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(origin&&!['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin))return reply(403,{error:'Origem não autorizada.'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,{error:'Método indisponível.'});
  if(!enabled)return reply(503,{error:'Registro de teste indisponível.'});
  const auth=req.headers.get('authorization');if(!auth||!/^Bearer [^\s]+$/.test(auth))return reply(401,{error:'Sessão necessária.'});
  let input;
  try{
   const reader=req.body?.getReader();if(!reader)throw Error('invalid');
   let n=0,raw='';const decoder=new TextDecoder('utf-8',{fatal:true});
   try{while(true){const {done,value}=await reader.read();if(done)break;n+=value.length;if(n>2048)throw Error('large');raw+=decoder.decode(value,{stream:true})}input=JSON.parse(raw+decoder.decode())}
   finally{void reader.cancel().catch(()=>{});reader.releaseLock()}
  }catch{return reply(400,{error:'Solicitação inválida.'})}
  if(!input||Object.keys(input).some(k=>!['store_id','revision','confirmed'].includes(k))||!uuid.test(input.store_id||'')||!Number.isSafeInteger(input.revision)||input.revision<1||input.confirmed!==true)return reply(400,{error:'Confirme a configuração de teste.'});
  try{
   const c=await claim({p_store:input.store_id,p_revision:input.revision,p_confirmed:true},auth);
   if(!uuid.test(c?.claim||'')||!uuid.test(c.receiver_id||'')||c.revision!==input.revision)return reply(403,{error:'Autorização não confirmada.'});
   const ctx=await begin({p_store:input.store_id,p_claim:c.claim});
   if(ctx?.store_id!==input.store_id||ctx.claim!==c.claim||ctx.receiver_id!==c.receiver_id||ctx.revision!==c.revision||ctx.environment!=='sandbox')return reply(503,{error:'Registro não confirmado. Consulte a situação antes de tentar novamente.'});
   const result=await registerMerchantLalamoveSandbox(ctx,{finish,resolveKey,fetcher,now});
   return reply(result.registration_state==='registered'?200:409,result);
  }catch{return reply(503,{error:'Registro não confirmado. Consulte a situação antes de tentar novamente.'})}
 };
}
