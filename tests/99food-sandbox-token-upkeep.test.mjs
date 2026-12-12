import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash,createCipheriv,createDecipheriv,hkdfSync} from 'node:crypto';
import {renewSandboxToken as run} from '../supabase/functions/_shared/99food-sandbox-token-upkeep.mjs';
const scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
const master=Buffer.alloc(32,3),key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32)),iv=Buffer.alloc(12,4);
const aad=(kind,extra='')=>Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,kind,extra]));
const c=createCipheriv('aes-256-gcm',key,iv);c.setAAD(aad('app-secret'));
const secretCipher=Buffer.concat([iv,c.update('test-secret'),c.final(),c.getAuthTag()]).toString('base64url');
function fixture(responses,over={}){
 const calls=[],commits=[],sleeps=[];let i=0;
 const deps={inspect:async()=>({ready:true,expiration:1001}),reserve:async()=>({acquired:true,id:'lease',secretCipher}),now:()=>1000,getMasterKey:async()=>master.toString('base64'),sleep:async ms=>sleeps.push(ms),fetchImpl:async (u,o)=>{calls.push({u,o});return new Response(JSON.stringify(responses[i++]))},commit:async x=>{commits.push(x);return true},...over};
 return {deps,calls,commits,sleeps};
}
const token={errno:0,data:{app_id:scope.appId,app_shop_id:scope.appShopId,auth_token:'new-test-token',token_expiration_time:2500}};
const req={scope,enabled:true};
test('healthy cache and disabled pilot do not request token',async()=>{const x=fixture([],{inspect:async()=>({ready:true,expiration:1600})});assert.equal((await run(req,x.deps)).status,'current');assert.equal((await run({...req,enabled:false},x.deps)).status,'disabled');assert.equal(x.calls.length,0)});
test('active lease prevents duplicate credential operation',async()=>{const x=fixture([],{reserve:async()=>null});assert.equal((await run(req,x.deps)).status,'reserved');assert.equal(x.calls.length,0)});
test('expired-token response refreshes once, waits, and commits encrypted new token',async()=>{const x=fixture([{errno:10102},{errno:0,data:true},token]);assert.equal((await run(req,x.deps)).status,'renewed');assert.deepEqual(x.calls.map(v=>v.u.pathname),['/v1/auth/authtoken/get','/v1/auth/authtoken/refresh','/v1/auth/authtoken/get']);assert.deepEqual(x.sleeps,[125000]);assert.equal(x.commits.length,1);const b=Buffer.from(x.commits[0].cipher,'base64url');const d=createDecipheriv('aes-256-gcm',key,b.subarray(0,12));d.setAAD(aad('auth-token','2500'));d.setAuthTag(b.subarray(-16));assert.equal(Buffer.concat([d.update(b.subarray(12,-16)),d.final()]).toString(),'new-test-token');const p=x.calls[0].u.searchParams;const raw=[...p.keys()].filter(k=>k!=='sign').sort().map(k=>k+'='+p.get(k)).join('&')+'test-secret';assert.equal(p.get('sign'),createHash('md5').update(raw).digest('hex'));});
test('unknown error never triggers refresh',async()=>{const x=fixture([{errno:123}]);assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.calls.length,1);assert.equal(x.commits.length,0)});
test('wrong shop response or failed refresh never updates cache',async()=>{for(const responses of [[{...token,data:{...token.data,app_shop_id:'wrong'}}],[{errno:10102},{errno:0,data:false}]]){const x=fixture(responses);assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.commits.length,0)}});

const validOld={...token,data:{...token.data,token_expiration_time:1450}};
test('preventive renewal while old token is valid requires strictly newer expiry',async()=>{
 const x=fixture([validOld,{errno:0,data:true},validOld,token],{inspect:async()=>({ready:true,expiration:1450})});
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(x.sleeps,[125000,31000]);
 assert.equal(x.calls.filter(v=>v.u.pathname.endsWith('/refresh')).length,1);
 assert.equal(x.commits[0].expiration,2500);
});
test('old token after refresh never marks rotation confirmed',async()=>{
 const x=fixture([validOld,{errno:0,data:true},validOld,validOld],{inspect:async()=>({ready:true,expiration:1450})});
 assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.commits.length,0);
});
test('GET discovers newer issuance without another refresh',async()=>{
 const x=fixture([validOld],{inspect:async()=>({ready:true,expiration:1400})});
 assert.equal((await run(req,x.deps)).status,'near_expiry');assert.equal(x.calls.length,1);assert.equal(x.commits.length,1);
});
test('regressive or foreign token cannot authorize refresh',async()=>{
 for(const first of [validOld,{...validOld,data:{...validOld.data,app_shop_id:'other'}}]){
  const x=fixture([first],{inspect:async()=>({ready:true,expiration:1500})});
  assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.calls.length,1);assert.equal(x.commits.length,0);
 }
});

test('overlap probe is opt-in, bounded and failure after refresh does not abandon renewal',async()=>{
 const seen=[];
 const x=fixture([validOld,{errno:0,data:true},token],{inspect:async()=>({ready:true,expiration:1450}),observeOldToken:async v=>{seen.push(v.stage);return v.stage==='before_refresh';}});
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(seen,['before_refresh','refresh_accepted','before_new_token_read','new_token_observed']);
 assert.equal(x.commits.length,1);
});
test('probe without baseline does not request refresh',async()=>{
 const x=fixture([validOld],{inspect:async()=>({ready:true,expiration:1450}),observeOldToken:async()=>false});
 assert.equal((await run(req,x.deps)).status,'review');
 assert.equal(x.calls.length,1);assert.equal(x.commits.length,0);
});

test('optional observation failure never prevents regular renewal',async()=>{
 const seen=[];
 const x=fixture([validOld,{errno:0,data:true},token],{inspect:async()=>({ready:true,expiration:1450}),requireOverlapBaseline:false,observeOldToken:async v=>{seen.push(v.stage);return false}});
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(seen,['before_refresh']);
 assert.equal(x.commits.length,1);
});

test('independent renewal publishes verified old cache only after refresh and before waiting',async()=>{
 const events=[];
 const x=fixture([validOld,{errno:0,data:true},token],{
  inspect:async()=>({ready:true,expiration:1450}),
  observeOldToken:async v=>{events.push(v.stage);return true;},
  publishUsableOld:async v=>{events.push('publish');assert.equal(v.expiration,1450);return true;},
  closeOverlap:async()=>{events.push('close');return true;},
  sleep:async()=>{events.push('wait');}
 });
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(events,['before_refresh','refresh_accepted','publish','wait','before_new_token_read','new_token_observed']);
 assert.equal(x.commits[0].expiration,2500);
});
test('unconfirmed old token cannot open overlap; failed later read closes exact proof',async()=>{
 for(const failStage of ['refresh_accepted','before_new_token_read']){
  const events=[];
  const x=fixture([validOld,{errno:0,data:true},token],{
   inspect:async()=>({ready:true,expiration:1450}),
   observeOldToken:async v=>v.stage!==failStage,
   publishUsableOld:async()=>{events.push('publish');return true;},
   closeOverlap:async v=>{events.push('close');assert.equal(v.expiration,1450);return true;}
  });
  assert.equal((await run(req,x.deps)).status,'renewed');
  assert.deepEqual(events,failStage==='refresh_accepted'?[]:['publish','close']);
 }
});
test('failed issuance closes the old proof, never advertises a new credential',async()=>{
 const events=[];
 const x=fixture([validOld,{errno:0,data:true},validOld,validOld],{
  inspect:async()=>({ready:true,expiration:1450}),
  observeOldToken:async()=>true,
  publishUsableOld:async()=>{events.push('publish');return true;},
  closeOverlap:async()=>{events.push('close');return true;}
 });
 assert.equal((await run(req,x.deps)).status,'review');
 assert.deepEqual(events,['publish','close']);assert.equal(x.commits.length,0);
});
test('without official overlap observer the old cache is never published',async()=>{
 let published=0;
 const x=fixture([validOld,{errno:0,data:true},token],{
  inspect:async()=>({ready:true,expiration:1450}),
  publishUsableOld:async()=>{published++;return true;},
  closeOverlap:async()=>true
 });
 assert.equal((await run(req,x.deps)).status,'renewed');assert.equal(published,0);
});

test('temporary post-refresh read failure recovers overlap after ten seconds instead of waiting 125',async()=>{
 const events=[];let after=0;
 const x=fixture([validOld,{errno:0,data:true},token],{
  inspect:async()=>({ready:true,expiration:1450}),
  observeOldToken:async v=>{events.push(v.stage);return v.stage!=='refresh_accepted'||++after===2;},
  publishUsableOld:async v=>{events.push('publish');assert.equal(v.expiration,1450);return true;},
  closeOverlap:async()=>true,
  sleep:async ms=>events.push(ms)
 });
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(events,['before_refresh','refresh_accepted',10000,'refresh_accepted','publish',115000,'before_new_token_read','new_token_observed']);
 assert.equal(x.calls.filter(v=>v.u.pathname.endsWith('/refresh')).length,1);
});
test('optional baseline failure may recover only with affirmative post-refresh proof',async()=>{
 const events=[];
 const x=fixture([validOld,{errno:0,data:true},token],{
  inspect:async()=>({ready:true,expiration:1450}),requireOverlapBaseline:false,
  observeOldToken:async v=>{events.push(v.stage);return v.stage!=='before_refresh';},
  publishUsableOld:async()=>{events.push('publish');return true;},closeOverlap:async()=>true
 });
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.deepEqual(events,['before_refresh','refresh_accepted','publish','before_new_token_read','new_token_observed']);
});
test('persistent failed read remains fail closed and retry budget is bounded',async()=>{
 let after=0,published=0;
 const x=fixture([validOld,{errno:0,data:true},token],{
  inspect:async()=>({ready:true,expiration:1450}),
  observeOldToken:async v=>{if(v.stage==='refresh_accepted'){after++;return false;}return true;},
  publishUsableOld:async()=>{published++;return true;},closeOverlap:async()=>true
 });
 assert.equal((await run(req,x.deps)).status,'renewed');
 assert.equal(after,4);assert.equal(published,0);
 assert.deepEqual(x.sleeps,[10000,10000,10000,95000]);
 assert.equal(x.calls.filter(v=>v.u.pathname.endsWith('/refresh')).length,1);
});
