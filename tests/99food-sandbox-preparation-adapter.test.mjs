import test from 'node:test';
import assert from 'node:assert/strict';
import {createCipheriv,hkdfSync} from 'node:crypto';
import {createSandboxPreparationAdapter} from '../supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs';
import {executeSandboxAction} from '../supabase/functions/_shared/99food-sandbox-action-executor.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const localId='22222222-2222-4222-8222-222222222222',actorId='33333333-3333-4333-8333-333333333333',jid='44444444-4444-4444-8444-444444444444';
const master=Buffer.alloc(32,3),expiration=Math.floor(Date.now()/1000)+600;
const key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));
const iv=Buffer.alloc(12,2),c=createCipheriv('aes-256-gcm',key,iv);
c.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,'auth-token',String(expiration)])));
const cipher=Buffer.concat([iv,c.update('synthetic-token'),c.final(),c.getAuthTag()]).toString('base64url');
const local={id:localId,store_id:scope.storeId,source:'99food',request_id:sandboxRequestId(scope),status:'accepted',preparation_status:'preparing',receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',external_order_id:scope.orderId,logistics:'loja',provider_status:200}};
function fixture(over={}){
 const calls=[],http=[];let status=200;const account={store_id:scope.storeId,app_id:scope.appId,shop_id:scope.shopId,app_shop_id:scope.appShopId,revision:3,token_cipher:cipher,expiration_raw:expiration};
 const query=async(s,p)=>{calls.push({s,p});if(s.includes('token_cache'))return{rows:[account]};if(s.includes('FROM public.orders'))return{rows:[local]};if(s.includes('food99_reserve_action'))return{rows:[{id:jid}]};if(s.includes('food99_record_action')||s.includes('food99_commit_preparation'))return{rows:[{ok:true}]};throw Error('unexpected_sql')};
 const fetchImpl=async(u,o)=>{http.push({u,o});if(o.method==='POST'){status=400;return new Response('{"errno":0,"data":true}')}return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}))};
 const opts={query,pilotScope:scope,enabled:true,getMasterKey:async()=>master.toString('base64'),authorize:async()=>true,legacyJournalExists:async()=>false,fetchImpl,...over};
 return{adapter:createSandboxPreparationAdapter(opts),opts,calls,http,account};
}
const request={scope,localId,actorId,action:'ready'};
test('ready passes through token decryption, reservation, official status and journal commit',async()=>{const x=fixture();assert.deepEqual(await executeSandboxAction(request,x.adapter),{status:'confirmed',providerStatus:400});assert.equal(x.http.filter(x=>x.o.method==='POST').length,1);assert.equal(x.http[0].u.searchParams.get('auth_token'),'synthetic-token');assert.ok(x.calls.some(x=>x.s.includes('food99_record_action')&&x.p[2]===0));assert.ok(x.calls.some(x=>x.s.includes('food99_commit_preparation')&&x.p[1]===400));assert.ok(!JSON.stringify(x.calls).includes('synthetic-token'))});
test('old file reservation prevents sending again',async()=>{const x=fixture({legacyJournalExists:async()=>true});assert.equal((await executeSandboxAction(request,x.adapter)).status,'reconciliation_required');assert.equal(x.http.filter(x=>x.o.method==='POST').length,0)});
test('unauthorized actor fails before queries',async()=>{const x=fixture({authorize:async()=>false});await assert.rejects(executeSandboxAction(request,x.adapter),/not_authorized/);assert.equal(x.calls.length,0)});
test('another credential scope cannot read vault',async()=>{const x=fixture();await assert.rejects(executeSandboxAction({...request,scope:{...scope,storeId:localId}},x.adapter),/pilot_scope_mismatch/);assert.equal(x.calls.length,0)});
test('wrong key fails closed before HTTP',async()=>{const x=fixture({getMasterKey:async()=>Buffer.alloc(32,8).toString('base64')});await assert.rejects(executeSandboxAction(request,x.adapter),/token_decryption_failed/);assert.equal(x.http.length,0)});
test('disabled worker rejects initialization',()=>{const x=fixture();assert.throws(()=>createSandboxPreparationAdapter({...x.opts,enabled:false}),/worker_disabled/)});
test('courier completion not enabled by preparation adapter',async()=>{const x=fixture();await assert.rejects(executeSandboxAction({...request,action:'verify_code',code:'0173'},x.adapter),/not_authorized/);assert.equal(x.calls.length,0)});
