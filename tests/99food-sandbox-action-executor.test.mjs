import test from 'node:test';
import assert from 'node:assert/strict';
import {executeSandboxAction as run} from '../supabase/functions/_shared/99food-sandbox-action-executor.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const localId='22222222-2222-4222-8222-222222222222',actorId='33333333-3333-4333-8333-333333333333',journalId='44444444-4444-4444-8444-444444444444';
function fixture(action='ready',opts={}) {
 const start=action==='confirm'?100:action==='ready'?200:400;
 const end=action==='confirm'?200:action==='ready'?400:600;
 const local={id:localId,store_id:scope.storeId,source:'99food',request_id:sandboxRequestId(scope),status:start===100?'pending':'accepted',preparation_status:start===400?'ready':'preparing',receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',external_order_id:scope.orderId,logistics:'loja',provider_status:start}};
 const events=[];let reads=0,held=false;
 const detail=status=>({errno:0,data:{is_test:1,order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}});
 const adapter={
  async authorizeAndLoad(){events.push('auth');return local},
  async detail(){events.push('read');return detail(reads++?end:start)},
  async reserve(input){events.push(['reserve',input]);if(held)return{acquired:false};held=true;return{acquired:true,id:journalId}},
  async send(s,p){events.push(['send',p]);return{httpOk:true,errno:0,data:true}},
  async record(x){events.push(['record',x])},
  async commit(x){events.push(['commit',x]);return true},
  ...opts
 };
 return {adapter,local,events,req:{scope,localId,actorId,action,...(action==='verify_code'?{code:'0173'}:{})},detail};
}
const calls=(x,name)=>x.events.filter(e=>Array.isArray(e)&&e[0]===name);
test('ready only commits after official action and detail',async()=>{const x=fixture();assert.deepEqual(await run(x.req,x.adapter),{status:'confirmed',providerStatus:400});assert.equal(calls(x,'send')[0][1].path,'/v1/order/order/ready');assert.deepEqual(calls(x,'commit')[0][1].transition,{status:'accepted',preparation_status:'ready'});assert.ok(x.events.indexOf(calls(x,'reserve')[0])<x.events.indexOf(calls(x,'send')[0]));});
test('confirm only commits after acknowledged acceptance',async()=>{const x=fixture('confirm');assert.equal((await run(x.req,x.adapter)).providerStatus,200);assert.equal(calls(x,'commit')[0][1].transition.status,'accepted');});
test('verified code requires status 600 and excludes code from journal',async()=>{const x=fixture('verify_code');assert.equal((await run(x.req,x.adapter)).providerStatus,600);assert.equal(calls(x,'send')[0][1].parameters.delivery_code,173);for(const key of ['reserve','record','commit'])assert.ok(!JSON.stringify(calls(x,key)).includes('0173'));assert.equal(calls(x,'commit')[0][1].transition.deliveryCompletion,'provider_verified_code');});
test('no duplicate send after reserved action',async()=>{const x=fixture('ready',{reserve:async()=>({acquired:false})});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'send').length,0);});
test('transport failure never commits',async()=>{const x=fixture('ready',{send:async()=>{throw Error('timeout')}});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'commit').length,0);});
test('generic provider rejection never becomes incorrect code or completed',async()=>{const x=fixture('verify_code',{send:async()=>({httpOk:true,errno:123})});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'commit').length,0);});
test('provider status 400 without ready acknowledgement cannot commit',async()=>{const x=fixture('ready',{send:async()=>({httpOk:true,errno:3})});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'commit').length,0);});
test('code response without official completion does not commit',async()=>{const x=fixture('verify_code');x.adapter.detail=async()=>x.detail(400);assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'commit').length,0);});
test('scope mismatch cannot send',async()=>{const x=fixture();x.local.store_id=localId;await assert.rejects(run(x.req,x.adapter),/local_scope_mismatch/);assert.equal(calls(x,'send').length,0);});
test('iFood source blocked',async()=>{const x=fixture();x.local.source='ifood';await assert.rejects(run(x.req,x.adapter),/local_scope_mismatch/);assert.equal(calls(x,'send').length,0);});
test('non-test official response blocked',async()=>{const x=fixture();x.adapter.detail=async()=>{const r=x.detail(200);r.data.is_test=0;return r};await assert.rejects(run(x.req,x.adapter),/provider_test_marker_required/);assert.equal(calls(x,'send').length,0);});
test('invalid code format rejected before authorization',async()=>{const x=fixture('verify_code');await assert.rejects(run({...x.req,code:'173'},x.adapter),/invalid_code_format/);assert.equal(x.events.length,0);});
test('cancellation before ready cannot send',async()=>{const x=fixture();x.adapter.detail=async()=>x.detail(922);await assert.rejects(run(x.req,x.adapter),/action_blocked/);assert.equal(calls(x,'send').length,0);});
test('failed local compare and swap requires reconciliation',async()=>{const x=fixture('ready',{commit:async()=>false});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');});
test('12040 with unchanged official active state releases only a durable invalid-code attempt',async()=>{const x=fixture('verify_code',{send:async()=>({httpOk:true,errno:12040}),rejectInvalidCode:async evidence=>{assert.equal(evidence.providerErrno,12040);assert.equal(evidence.providerStatus,400);assert.ok(!JSON.stringify(evidence).includes('0173'));return true}});x.adapter.detail=async()=>x.detail(400);assert.deepEqual(await run(x.req,x.adapter),{status:'invalid_code'});assert.equal(calls(x,'commit').length,0);});
test('12040 with provider already completed requires reconciliation, not retry',async()=>{let releases=0;const x=fixture('verify_code',{send:async()=>({httpOk:true,errno:12040}),rejectInvalidCode:async()=>{releases++;return true}});assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');assert.equal(releases,0);});
test('12040 without durable rejection record stays uncertain',async()=>{const x=fixture('verify_code',{send:async()=>({httpOk:true,errno:12040}),rejectInvalidCode:async()=>false});x.adapter.detail=async()=>x.detail(400);assert.equal((await run(x.req,x.adapter)).status,'reconciliation_required');});

test('system automatic confirmation uses same verified action but no manager identity',async()=>{const x=fixture('confirm',{beforeAutomaticSend:async({actorId,action})=>actorId===null&&action==='confirm'});const result=await run({...x.req,actorId:null,automatic:true},x.adapter);assert.equal(result.providerStatus,200);assert.equal(calls(x,'reserve')[0][1].actorId,null);assert.equal(calls(x,'commit')[0][1].actorId,null);});
test('automatic mode switched off before send holds journal and does not POST',async()=>{const x=fixture('confirm',{beforeAutomaticSend:async()=>false});assert.deepEqual(await run({...x.req,actorId:null,automatic:true},x.adapter),{status:'reconciliation_required'});assert.equal(calls(x,'send').length,0);assert.equal(calls(x,'commit').length,0);});
test('system identity cannot execute ready or ordinary manual request',async()=>{const x=fixture('ready');await assert.rejects(run({...x.req,actorId:null,automatic:true},x.adapter),/invalid_request/);await assert.rejects(run({...x.req,actorId:null},x.adapter),/invalid_request/);assert.equal(x.events.length,0);});

test('merchant cancellation requires acknowledgement and fresh cancelled state, preserves custody',async()=>{const x=fixture('cancel');let reads=0;x.adapter.detail=async()=>x.detail(reads++?921:400);const r=await run({...x.req,reasonId:1080,reason:'Teste'},x.adapter);assert.deepEqual(r,{status:'confirmed',providerStatus:921});assert.equal(calls(x,'send')[0][1].path,'/v1/order/order/cancel');assert.ok(x.events.indexOf(calls(x,'reserve')[0])<x.events.indexOf(calls(x,'send')[0]));assert.deepEqual(calls(x,'commit')[0][1].transition,{status:'cancelled',preserveCustody:true,refundReviewRequired:true});});
test('cancel with unchanged or completed official status never commits',async()=>{for(const terminal of [400,600]){const x=fixture('cancel');let reads=0;x.adapter.detail=async()=>x.detail(reads++?terminal:400);assert.equal((await run({...x.req,reasonId:1080,reason:'Teste'},x.adapter)).status,'reconciliation_required');assert.equal(calls(x,'commit').length,0);}});
test('cancel needs valid reason and matching current state; cannot send as automatic',async()=>{const x=fixture('cancel');await assert.rejects(run({...x.req,reasonId:1080},x.adapter),/reason_required/);assert.equal(calls(x,'send').length,0);const y=fixture('cancel');y.adapter.detail=async()=>y.detail(500);await assert.rejects(run({...y.req,reasonId:1080,reason:'Teste'},y.adapter),/provider_state_conflict/);assert.equal(calls(y,'send').length,0);await assert.rejects(run({...y.req,actorId:null,automatic:true,reasonId:1080,reason:'Teste'},y.adapter),/invalid_request/);});

test('local ready 200 can cancel only through reserved official cancellation',async()=>{
 const x=fixture('cancel');x.local.receipt.provider_status=200;x.local.receipt.provider_ready_at_status_200=true;
 let reads=0;x.adapter.detail=async()=>x.detail(reads++?921:200);
 assert.deepEqual(await run({...x.req,reasonId:1010},x.adapter),{status:'confirmed',providerStatus:921});
 assert.equal(calls(x,'reserve')[0][1].expectedProviderState,200);
 assert.equal(calls(x,'send').length,1);
 const y=fixture('cancel');y.local.receipt.provider_status=200;y.adapter.detail=async()=>y.detail(200);
 await assert.rejects(run({...y.req,reasonId:1010},y.adapter),/local_state_blocked/);
 assert.equal(calls(y,'send').length,0);
 const z=fixture('cancel');z.local.receipt.provider_status=200;z.local.receipt.provider_ready_at_status_200=true;
 z.adapter.detail=async()=>z.detail(200);z.adapter.reserve=async()=>({acquired:false});
 assert.equal((await run({...z.req,reasonId:1010},z.adapter)).status,'reconciliation_required');
 assert.equal(calls(z,'send').length,0);
});
