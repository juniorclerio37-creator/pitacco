import { createAsaasWebhook } from './handler.mjs';
import {resolveAsaasProduction} from './asaas-managed.mjs';
const environment=Deno.env.get('ASAAS_ENVIRONMENT')||Deno.env.get('ASAAS_ENV');
const supabaseUrl=Deno.env.get('SUPABASE_URL'),serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
const legacy={api_key:Deno.env.get('ASAAS_API_KEY'),webhook_token:Deno.env.get('ASAAS_WEBHOOK_TOKEN')};
Deno.serve(async req=>{
 if(environment!=='production')return createAsaasWebhook({environment,token:legacy.webhook_token,apiKey:legacy.api_key,supabaseUrl,serviceKey})(req);
 if(req.method!=='POST')return new Response(null,{status:405});
 if(!req.headers.get('asaas-access-token'))return new Response(null,{status:401});
 try{
  const c=await resolveAsaasProduction(supabaseUrl,serviceKey,legacy);
  return await createAsaasWebhook({environment,token:c.webhook_token,apiKey:c.api_key,supabaseUrl,serviceKey})(req);
 }catch{return Response.json({error:'Integração indisponível'},{status:503,headers:{'cache-control':'no-store'}});}
});
