import {create99EntregaQuoteRunner,create99EntregaPortalDispatchRunner,create99EntregaPortalCancelRunner} from '../_shared/integration-99entrega-quote-runner.mjs';
import {createPartnerSandboxQuotePreview,resolveLalamoveEnrolledFixture} from '../_shared/integration-partner-sandbox-quote-preview.mjs';
import {prepareApprovedDeliveryScenario} from '../_shared/integration-sandbox-scenario-preparation.mjs';
import {createSandboxSendHandler} from './handler.mjs';
import {createSandboxCancelRunner} from '../_shared/integration-delivery-sandbox-cancel-runner.mjs';
import {createSandboxDispatchRunner} from '../_shared/integration-delivery-sandbox-dispatch-runner.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),publicKey=env('SUPABASE_ANON_KEY'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let masterKey:Uint8Array|null=null;
try{const s=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(s)){const b=Uint8Array.from(atob(s),c=>c.charCodeAt(0));if(b.length===32&&btoa(String.fromCharCode(...b))===s)masterKey=b}}catch{/* unavailable */}
type FixtureEntry={provider:string,store_id:string,fixture:Record<string,unknown>};
let fixtures:Record<string,FixtureEntry>={};
try{const raw=env('PITACCO_DELIVERY_SANDBOX_FIXTURES');if(raw&&raw.length<=65536){const parsed=JSON.parse(raw);if(parsed&&typeof parsed==='object'&&!Array.isArray(parsed))fixtures=parsed}}catch{/* unavailable */}
async function rpc(name:string,body:unknown,auth:string,key:string){
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{authorization:auth,apikey:key,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('rpc_unavailable');return r.json();
}
const sendConfigured=env('PITACCO_DELIVERY_SANDBOX_SEND_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
const cancelEnabled=env('PITACCO_DELIVERY_SANDBOX_CANCEL_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
// Independently approved provider sandbox fixture, never an actual sale.
let fixture99:{accountId:string,credentialRevision:number,fixture:Record<string,unknown>}|null=null;
try{const raw=env('PITACCO_99ENTREGA_SANDBOX_QUOTE_FIXTURE');if(raw&&raw.length<=16000)fixture99=JSON.parse(raw)}catch{/* unavailable */}
type Store99Fixture={storeId:string,accountId:string,credentialRevision:number,approvedUntil:string,fixture:Record<string,unknown>};
let store99Fixtures:Store99Fixture[]=[];
try{const raw=env('PITACCO_99ENTREGA_STORE_QUOTE_FIXTURES');if(raw&&raw.length<=65536){const f=JSON.parse(raw);if(Array.isArray(f)&&f.length<=64)store99Fixtures=f}}catch{/* unavailable */}
const storeQuote99Enabled=env('PITACCO_99ENTREGA_STORE_QUOTE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey&&store99Fixtures.length);
const storeSend99Enabled=storeQuote99Enabled&&env('PITACCO_99ENTREGA_STORE_SEND_ENABLED')==='true';
const storeCancel99Enabled=env('PITACCO_99ENTREGA_STORE_CANCEL_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
const storeReconcile99Enabled=env('PITACCO_99ENTREGA_STORE_RECONCILE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
const quote99Enabled=env('PITACCO_99ENTREGA_SANDBOX_QUOTE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey&&fixture99);
const send99Enabled=env('PITACCO_99ENTREGA_SANDBOX_SEND_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey&&fixture99);
const cancel99Enabled=env('PITACCO_99ENTREGA_SANDBOX_CANCEL_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
const reconcile99Enabled=env('PITACCO_99ENTREGA_SANDBOX_RECONCILE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
// Explicitly approved synthetic test addresses only, never browser input.
type PartnerQuoteFixture={provider:string,storeId:string,credentialRevision:number,accountReference:string,approvedUntil:string,cityCode?:string,orderId?:string,orderFingerprint?:string,dispatchFixture?:Record<string,unknown>,pickup:Record<string,unknown>,dropoff:Record<string,unknown>};
let quoteFixtures:PartnerQuoteFixture[]=[];
try{const raw=env('PITACCO_PARTNER_SANDBOX_QUOTE_FIXTURES');if(raw&&raw.length<=32000){const v=JSON.parse(raw);if(Array.isArray(v)&&v.length<=32)quoteFixtures=v}}catch{/* unavailable */}
const partnerQuoteEnabled=env('PITACCO_PARTNER_SANDBOX_QUOTE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey&&quoteFixtures.length);
const lalamoveEnrollEnabled=partnerQuoteEnabled&&env('PITACCO_LALAMOVE_SANDBOX_ENROLL_ENABLED')==='true';
const enabled=sendConfigured&&(Object.keys(fixtures).length>0||quoteFixtures.some(f=>f?.provider==='lalamove'&&f.orderId&&f.dispatchFixture));
Deno.serve(createSandboxSendHandler({
 prepareScenario:async({provider,storeId,auth}:{provider:string,storeId:string,auth:string})=>{
  if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');
  const s=await rpc(provider==='99entrega'?'pitacco_owner_99entrega_store_quote_authorize':'pitacco_owner_partner_sandbox_quote_authorize',provider==='99entrega'?{p_store:storeId}:{p_store:storeId,p_provider:provider},auth,publicKey);
  return prepareApprovedDeliveryScenario({scope:s,provider,storeId,storeFixtures:store99Fixtures,partnerFixtures:quoteFixtures,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),flags:{storeQuote99:storeQuote99Enabled,partnerQuote:partnerQuoteEnabled,lalamoveEnroll:lalamoveEnrollEnabled}});
 },partnerQuoteEnabled,lalamoveEnrollEnabled,storeQuote99Enabled,storeSend99Enabled,storeCancel99Enabled,storeReconcile99Enabled,
 authorizeStoreCancel99:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_store_cancel_authorize',body,auth,publicKey)},
 runStoreCancel99:async(input:{storeId:string,intentId:string,accountId:string,credentialRevision:number,reconcile:boolean,recheck:()=>Promise<void>})=>{
  if(!(input.reconcile?storeReconcile99Enabled:storeCancel99Enabled)||!masterKey)throw Error('disabled');
  return create99EntregaPortalCancelRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey)})(input);
 },
 authorizeStoreSend99:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_store_send_authorize',body,auth,publicKey)},
 runStoreSend99:async(input:{storeId:string,scenarioId:string,reservationId:string,accountId:string,credentialRevision:number,feeCents:number,recheck:()=>Promise<void>})=>{
  if(!storeSend99Enabled||!masterKey)throw Error('disabled');
  const f=store99Fixtures.filter(x=>x?.storeId===input.storeId&&x.accountId===input.accountId&&x.credentialRevision===input.credentialRevision&&Date.parse(x.approvedUntil)>Date.now());
  if(f.length!==1)throw Error('fixture_unavailable');const approved=f[0];
  return create99EntregaPortalDispatchRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),loadFixture:async(accountId:string,revision:number,storeId:string|null)=>approved.accountId===accountId&&approved.credentialRevision===revision&&approved.storeId===storeId&&Date.parse(approved.approvedUntil)>Date.now()?approved.fixture:null})({...input,recheck:async()=>{if(Date.parse(approved.approvedUntil)<=Date.now())throw Error('fixture_expired');await input.recheck()}});
 },
 authorizeStoreQuote99:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_store_quote_authorize',body,auth,publicKey)},
 runStoreQuote99:async(input:{storeId:string,accountId:string,credentialRevision:number,actorId:string,sessionId:string,recheck:()=>Promise<void>})=>{
  if(!storeQuote99Enabled||!masterKey)throw Error('disabled');
  const f=store99Fixtures.filter(x=>x?.storeId===input.storeId&&x.accountId===input.accountId&&x.credentialRevision===input.credentialRevision&&Date.parse(x.approvedUntil)>Date.now());
  if(f.length!==1)throw Error('fixture_unavailable');
  const approved=f[0];
  return create99EntregaQuoteRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),loadFixture:async(accountId:string,revision:number,storeId:string|null)=>approved.accountId===accountId&&approved.credentialRevision===revision&&approved.storeId===storeId&&Date.parse(approved.approvedUntil)>Date.now()?approved.fixture:null})({...input,recheck:async()=>{if(Date.parse(approved.approvedUntil)<=Date.now())throw Error('fixture_expired');await input.recheck()}});
 },
 authorizePartnerQuote:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_partner_sandbox_quote_authorize',body,auth,publicKey)},
 runPartnerQuote:async(input:{scope:{provider:string,storeId:string,credentialRevision:number,accountReference:string},recheck:()=>Promise<void>,enrollVehicle?:string|null})=>{
  if(!partnerQuoteEnabled||!masterKey||(input.enrollVehicle!=null&&!lalamoveEnrollEnabled))throw Error('disabled');
  return createPartnerSandboxQuotePreview({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),loadFixture:async(s:PartnerQuoteFixture)=>{const matches=quoteFixtures.filter(f=>f&&f.provider===s.provider&&f.storeId===s.storeId&&f.credentialRevision===s.credentialRevision&&f.accountReference===s.accountReference);return matches.length===1?matches[0]:null}})(input);
 },
 enabled,cancelEnabled,quote99Enabled,send99Enabled,cancel99Enabled,reconcile99Enabled,
 authorizeCancel99:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_cancel_authorize',body,auth,publicKey)},
 runCancel99:async(input:{intentId:string,accountId:string,credentialRevision:number,reconcile:boolean,recheck:()=>Promise<void>})=>{
  if(!(input.reconcile?reconcile99Enabled:cancel99Enabled)||!masterKey)throw Error('disabled');
  return create99EntregaPortalCancelRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey)})(input);
 },
 authorizeSend99:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_send_authorize',body,auth,publicKey)},
 runSend99:async(input:{scenarioId:string,reservationId:string,accountId:string,credentialRevision:number,feeCents:number,recheck:()=>Promise<void>})=>{
  if(!send99Enabled||!masterKey)throw Error('disabled');
  return create99EntregaPortalDispatchRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),loadFixture:async(accountId:string,revision:number)=>fixture99?.accountId===accountId&&fixture99?.credentialRevision===revision?fixture99.fixture:null})(input);
 },
 authorizeQuote99:(auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_99entrega_quote_authorize',{},auth,publicKey)},
 runQuote99:async(input:{accountId:string,credentialRevision:number,recheck:()=>Promise<void>})=>{
  if(!quote99Enabled||!masterKey)throw Error('disabled');
  return create99EntregaQuoteRunner({keyId,masterKey,rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),loadFixture:async(accountId:string,revision:number)=>fixture99?.accountId===accountId&&fixture99?.credentialRevision===revision?fixture99.fixture:null})(input);
 },
 authorizeCancel:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_delivery_sandbox_cancel_authorize',body,auth,publicKey)},
 runCancel:async({intentId,recheck}:{intentId:string,recheck:()=>Promise<void>})=>{
  if(!cancelEnabled||!masterKey)throw Error('disabled');
  return createSandboxCancelRunner({keyId,masterKey,rpc:async(name:string,body:unknown)=>{if(name==='pitacco_delivery_hub_sandbox_cancel_begin')await recheck();return rpc(name,body,'Bearer '+serviceKey,serviceKey)}})(intentId);
 },
 authorize:(body:unknown,auth:string)=>{if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');return rpc('pitacco_owner_delivery_sandbox_send_authorize',body,auth,publicKey)},
 loadFixture:async(id:string,provider:string,store:string,reservationId:string)=>{
  const f=Object.hasOwn(fixtures,id)?fixtures[id]:null;
  if(f)return f.provider===provider&&f.store_id===store?f.fixture:null;
  if(provider!=='lalamove')return null;
  const c=await rpc('pitacco_delivery_hub_sandbox_dispatch_context',{p_reservation:reservationId},'Bearer '+serviceKey,serviceKey);
  if(c?.reservationId!==reservationId||c.storeId!==store)return null;
  return resolveLalamoveEnrolledFixture(c,quoteFixtures);
 },
 run:async({reservationId,fixture,recheck}:{reservationId:string,fixture:Record<string,unknown>,recheck:()=>Promise<void>})=>{
  if(!enabled||!masterKey)throw Error('disabled');
  const runner=createSandboxDispatchRunner({keyId,masterKey,rpc:async(name:string,body:unknown)=>{
   if(name==='pitacco_delivery_hub_sandbox_begin')await recheck();
   return rpc(name,body,'Bearer '+serviceKey,serviceKey);
  }});
  return runner({reservationId,fixture});
 }
}));
