import {createCandidateTest} from './handler.mjs';
Deno.serve(createCandidateTest({
 url:Deno.env.get('SUPABASE_URL'),serviceKey:Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
 asaasEnvironment:Deno.env.get('ASAAS_ENVIRONMENT')||Deno.env.get('ASAAS_ENV'),
 asaasLegacy:{api_key:Deno.env.get('ASAAS_API_KEY'),webhook_token:Deno.env.get('ASAAS_WEBHOOK_TOKEN')},
 ifoodLegacy:{
  ifood_production:{client_id:Deno.env.get('IFOOD_PRODUCTION_CLIENT_ID'),client_secret:Deno.env.get('IFOOD_PRODUCTION_CLIENT_SECRET')},
  ifood_test:{client_id:Deno.env.get('IFOOD_CLIENT_ID'),client_secret:Deno.env.get('IFOOD_CLIENT_SECRET')}
 },
 rotationEnabled:Deno.env.get('PITACCO_ASAAS_MANAGED_ROTATION_ENABLED')==='true'
}));
