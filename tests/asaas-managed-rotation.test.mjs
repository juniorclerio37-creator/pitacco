import test from 'node:test';
import assert from 'node:assert/strict';
import {createCandidateTest} from '../supabase/functions/pitacco-provider-candidate-test/handler.mjs';
import {resolveAsaasProduction} from '../supabase/functions/pitacco-provider-candidate-test/asaas-managed.mjs';
const url='http://api-gw:8000',origin='https://admin.pitacco.com.br';
const actor='11111111-1111-4111-8111-111111111111',wallet='22222222-2222-4222-8222-222222222222';
const old={api_key:'old-fixture',webhook_token:'same-fixture'},next={api_key:'new-fixture',webhook_token:'same-fixture'};
function fixture({allowed=true,enabled=true,otherWallet=false,changedWebhook=false,managed=null,conflict=false}={}){
 const calls=[];
 const handler=createCandidateTest({url,serviceKey:'fixture',asaasLegacy:old,asaasEnvironment:'production',rotationEnabled:enabled,fetcher:async(target,options)=>{
 const path=String(target);calls.push(path);
 if(path.endsWith('/auth/v1/user'))return Response.json({id:actor});
 if(path.endsWith('/pitacco_provider_candidate_status'))return Response.json([], {status:allowed?200:403});
 if(path.endsWith('/pitacco_asaas_managed_runtime'))return Response.json(managed);
 if(path.endsWith('/pitacco_provider_candidate_read'))return Response.json({revision:actor,credentials:{...next,webhook_token:changedWebhook?'different':next.webhook_token}});
 if(path.endsWith('/wallets/'))return Response.json({hasMore:false,data:[{id:otherWallet&&options.headers.access_token===next.api_key?actor:wallet}]});
 if(path.endsWith('/pitacco_asaas_rotation_commit')){const args=JSON.parse(options.body);assert.equal(args.p_actor,actor);assert.equal(args.p_expected,managed?.revision??null);return Response.json({saved:true},{status:conflict?400:200});}
 throw Error('unexpected request');
 }});
 return {calls,handler,req:(action='activate')=>new Request(url,{method:'POST',headers:{origin,authorization:'Bearer user-fixture'},body:JSON.stringify({provider:'asaas_production',action})})};
}
test('production rotation stays blocked until explicitly enabled and requires owner access',async()=>{
 for(const options of [{enabled:false},{allowed:false}]){const f=fixture(options);assert.ok([403,409].includes((await f.handler(f.req())).status));assert.equal(f.calls.length,2);}
});
test('different wallet or webhook cannot commit a rotation',async()=>{
 for(const options of [{otherWallet:true},{changedWebhook:true}]){const f=fixture(options);assert.equal((await f.handler(f.req())).status,409);assert.ok(!f.calls.some(x=>x.endsWith('_rotation_commit')));}
});
test('same wallet and token can rotate and restore without returning credentials',async()=>{
 const f=fixture();const r=await f.handler(f.req());assert.equal(r.status,200);const d=await r.json();assert.equal(d.active,true);assert.doesNotMatch(JSON.stringify(d),/old-fixture|new-fixture|same-fixture/);
 const g=fixture({managed:{revision:actor,current:next,previous:old}});assert.equal((await g.handler(g.req('rollback'))).status,200);
 const conflict=fixture({conflict:true});assert.equal((await conflict.handler(conflict.req())).status,409);
});
test('runtime reads managed credentials or uses legacy only when no managed record exists',async()=>{
 assert.deepEqual(await resolveAsaasProduction(url,'fixture',old,async()=>Response.json(null)),old);
 assert.deepEqual(await resolveAsaasProduction(url,'fixture',old,async()=>Response.json({current:next})),next);
 await assert.rejects(()=>resolveAsaasProduction(url,'fixture',old,async()=>new Response(null,{status:503})));
});
