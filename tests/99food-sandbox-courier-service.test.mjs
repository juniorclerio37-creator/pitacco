import test from 'node:test';
import assert from 'node:assert/strict';
import {createCipheriv,hkdfSync} from 'node:crypto';
import {verifySandboxCourier,recoverSandboxCourier} from '../supabase/functions/_shared/99food-sandbox-courier-service.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const localId='22222222-2222-4222-8222-222222222222',actorId='33333333-3333-4333-8333-333333333333',jid='44444444-4444-4444-8444-444444444444',deliveryId='55555555-5555-4555-8555-555555555555';
const master=Buffer.alloc(32,3),expiration=Math.floor(Date.now()/1000)+600;
const key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));
const iv=Buffer.alloc(12,2),c=createCipheriv('aes-256-gcm',key,iv);
c.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,'auth-token',String(expiration)])));
const cipher=Buffer.concat([iv,c.update('synthetic-token'),c.final(),c.getAuthTag()]).toString('base64url');
const local={id:localId,store_id:scope.storeId,source:'99food',request_id:sandboxRequestId(scope),status:'accepted',preparation_status:'ready',receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',external_order_id:scope.orderId,logistics:'loja',provider_status:400}};
const context={status:'ready',store_id:scope.storeId,order_id:localId,external_order_id:scope.orderId};
const req={deliveryId,code:'0173',authorization:'Bearer synthetic'};
function fixture(over={},errno=0){
 const calls=[],http=[];let status=400;
 const query=async(s,p)=>{calls.push({s,p});if(s.includes('token_cache'))return {rows:[{store_id:scope.storeId,app_id:scope.appId,shop_id:scope.shopId,app_shop_id:scope.appShopId,revision:3,token_cipher:cipher,expiration_raw:expiration}]};if(s.includes('FROM public.orders'))return {rows:[local]};if(s.includes('food99_reserve_delivery_code_bound'))return {rows:[{result:{id:jid}}]};if(s.includes('food99_record_')||s.includes('food99_commit_delivery_code'))return {rows:[{ok:true}]};throw Error('unexpected_sql')};
 const fetchImpl=async(u,o)=>{http.push({u,o});if(o.method==='POST'){if(errno===0)status=600;return new Response(JSON.stringify({errno,data:errno===0}))}return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}))};
 return {calls,http,deps:{enabled:true,pilotScope:scope,query,validateActor:async()=>actorId,lookupContext:async()=>context,legacyJournalExists:async()=>false,getMasterKey:async()=>master.toString('base64'),fetchImpl,...over}};
}
test('official delivery verification uses exact courier delivery journal and status 600',async()=>{const x=fixture();assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'confirmed'});assert.equal(x.http.filter(v=>v.o.method==='POST').length,1);assert.ok(x.calls.some(v=>v.s.includes('food99_reserve_delivery_code')&&v.p[5]===deliveryId));assert.ok(x.calls.some(v=>v.s.includes('food99_commit_delivery_code')&&v.p[1]===deliveryId&&v.p[2]===600));assert.ok(!JSON.stringify(x.calls).includes('0173'));});
test('wrong code is rejected and released only with 12040 and active read',async()=>{const x=fixture({},12040);assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'invalid_code'});assert.ok(x.calls.some(v=>v.s.includes('food99_record_invalid_code')&&v.p[1]===12040&&v.p[2]===400));assert.ok(!x.calls.some(v=>v.s.includes('food99_commit_delivery_code')));});
test('already committed delivery never sends another code',async()=>{const x=fixture({lookupContext:async()=>({status:'confirmed'})});assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'confirmed'});assert.equal(x.http.length,0);});
test('disabled endpoint and denied courier never query provider',async()=>{for(const over of [{enabled:false},{validateActor:async()=>null},{lookupContext:async()=>({...context,store_id:actorId})}]){const x=fixture(over);assert.ok(['disabled','denied'].includes((await verifySandboxCourier(req,x.deps)).status));assert.equal(x.http.length,0);assert.equal(x.calls.length,0);}});

test('status recovers positive acknowledgement with a fresh official GET and no PIN POST',async()=>{
 const x=fixture();const query=x.deps.query;
 x.deps.query=async(s,p)=>s.includes('AS recoverable')?{rows:[{id:jid,recoverable:true}]}:query(s,p);
 x.deps.fetchImpl=async(u,o)=>{
  x.http.push({u,o});assert.equal(o.method,'GET');
  return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status:600,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}));
 };
 assert.deepEqual(await recoverSandboxCourier(req,x.deps),{status:'confirmed'});
 assert.ok(x.calls.some(v=>v.s.includes('food99_commit_delivery_code')&&v.p[0]===jid&&v.p[1]===deliveryId&&v.p[2]===600));
 assert.equal(x.http.length,1);
});
test('no durable acknowledgement means no provider request or local completion',async()=>{
 const x=fixture();x.deps.query=async()=>({rows:[]});
 assert.deepEqual(await recoverSandboxCourier(req,x.deps),{status:'ready'});assert.equal(x.http.length,0);
});
test('positive acknowledgement but still-active provider status stays pending',async()=>{
 const x=fixture();const query=x.deps.query;
 x.deps.query=async(s,p)=>s.includes('AS recoverable')?{rows:[{id:jid,recoverable:true}]}:query(s,p);
 assert.deepEqual(await recoverSandboxCourier(req,x.deps),{status:'reconciliation_required'});
 assert.equal(x.http.length,1);assert.equal(x.http[0].o.method,'GET');
 assert.ok(!x.calls.some(v=>v.s.includes('food99_commit_delivery_code')));
});
test('failed final provider read leaves positive PIN acknowledgement intact',async()=>{
 const x=fixture();let reads=0;const fetchImpl=x.deps.fetchImpl;
 x.deps.fetchImpl=async(u,o)=>{if(o.method==='GET'&&++reads===2)throw Error('offline');return fetchImpl(u,o);};
 assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'reconciliation_required'});
 const records=x.calls.filter(v=>v.s.includes('food99_record_action'));
 assert.equal(records.length,1);assert.equal(records[0].p[1],'api_acknowledged');
 assert.equal(x.http.filter(v=>v.o.method==='POST').length,1);
});

test('uncertain, mismatched or previously committed reservations never reopen PIN entry',async()=>{
 const x=fixture();x.deps.query=async()=>({rows:[{id:jid,recoverable:false}]});
 assert.deepEqual(await recoverSandboxCourier(req,x.deps),{status:'reconciliation_required'});
 assert.equal(x.http.length,0);
});

 test('known pre-reservation token failure never sends PIN',async()=>{
 const x=fixture({getMasterKey:async()=>''});
 assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'not_sent'});
 assert.equal(x.http.length,0);
 assert.ok(!x.calls.some(v=>v.s.includes('food99_reserve_delivery_code')));
 });
 test('reservation failure remains uncertain, never sends PIN',async()=>{
 const x=fixture();const query=x.deps.query;
 x.deps.query=async(s,p)=>{if(s.includes('food99_reserve_delivery_code'))throw Error('database unavailable');return query(s,p);};
 await assert.rejects(verifySandboxCourier(req,x.deps));
 assert.equal(x.http.filter(v=>v.o.method==='POST').length,0);
 });

test('exact atomic token guard rejection is known not sent, other SQL failures remain uncertain',async()=>{
 for(const code of ['55000','08006']){
  const x=fixture();const query=x.deps.query;
  x.deps.query=async(s,p)=>{if(s.includes('food99_reserve_delivery_code'))throw Object.assign(Error('99FOOD_TOKEN_UNAVAILABLE'),{code});return query(s,p);};
  if(code==='55000')assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'not_sent'});
  else await assert.rejects(verifySandboxCourier(req,x.deps));
  assert.equal(x.http.filter(v=>v.o.method==='POST').length,0);
 }
});

test('PIN POST uses credential bound before reservation, even if next cache read is unavailable',async()=>{
 const x=fixture();const query=x.deps.query;let reserved=false,posted=false;
 x.deps.query=async(s,p)=>{
  if(s.includes('food99_reserve_delivery_code_bound')){reserved=true;assert.match(p[11],/^[a-f0-9]{32}$/);assert.equal(p[12],expiration);}
  if(s.includes('token_cache')&&reserved&&!posted)throw Error('cache_unavailable');
  return query(s,p);
 };
 const fetchImpl=x.deps.fetchImpl;
 x.deps.fetchImpl=async(u,o)=>{if(o.method==='POST'){assert.ok(reserved);posted=true;assert.match(o.body,/"auth_token":"synthetic-token"/);}return fetchImpl(u,o)};
 assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'confirmed'});
 assert.equal(x.http.filter(v=>v.o.method==='POST').length,1);
});
test('changed credential at atomic reservation is known not sent',async()=>{
 const x=fixture();const query=x.deps.query;
 x.deps.query=async(s,p)=>s.includes('food99_reserve_delivery_code_bound')?{rows:[{result:{token_unavailable:true}}]}:query(s,p);
 assert.deepEqual(await verifySandboxCourier(req,x.deps),{status:'not_sent'});
 assert.equal(x.http.filter(v=>v.o.method==='POST').length,0);
});
