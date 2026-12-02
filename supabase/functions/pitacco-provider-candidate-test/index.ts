import {createCandidateTest} from './handler.mjs';
Deno.serve(createCandidateTest({url:Deno.env.get('SUPABASE_URL'),serviceKey:Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')}));
