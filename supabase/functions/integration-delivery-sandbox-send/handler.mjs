// Owner-authorized entrypoint; browser cannot provide contacts, addresses,
// tokens, provider URLs, a permit, or a reservation ID.
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const originAllowed='https://admin.pitacco.com.br';
async function read(req){
 const reader=req.body?.getReader();if(!reader)throw Error('invalid_body');
 let size=0,raw='';const decoder=new TextDecoder('utf-8',{fatal:true});
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>2048)throw Error('invalid_body');raw+=decoder.decode(value,{stream:true})}return JSON.parse(raw+decoder.decode())}
 finally{void reader.cancel().catch(()=>{});reader.releaseLock()}
}
export function createSandboxSendHandler({enabled,authorize,loadFixture,run,cancelEnabled=false,authorizeCancel,runCancel,quote99Enabled=false,authorizeQuote99,runQuote99,send99Enabled=false,authorizeSend99,runSend99,cancel99Enabled=false,reconcile99Enabled=false,authorizeCancel99,runCancel99,partnerQuoteEnabled=false,authorizePartnerQuote,runPartnerQuote,lalamoveEnrollEnabled=false,storeQuote99Enabled=false,authorizeStoreQuote99,runStoreQuote99,storeSend99Enabled=false,authorizeStoreSend99,runStoreSend99,storeCancel99Enabled=false,storeReconcile99Enabled=false,authorizeStoreCancel99,runStoreCancel99,prepareScenario}={}){
 return async req=>{
  const origin=req.headers.get('origin'),headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(origin===originAllowed){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,state,extra={})=>Response.json({state,...extra},{status,headers});
  if(origin&&origin!==originAllowed)return reply(403,'forbidden');
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,'method_not_allowed');

  const auth=req.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]+$/.test(auth)||auth.length>8192)return reply(401,'unauthorized');
  let input;try{input=await read(req)}catch{return reply(400,'invalid_request')}
  if(input?.action==='prepareScenario'){
   if(typeof prepareScenario!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,provider,store_id'||!uuid(input.store_id)||!['99entrega','lalamove','uber-direct'].includes(input.provider))return reply(400,'invalid_request');
   try{
    const d=await prepareScenario({provider:input.provider,storeId:input.store_id,auth});
    if(!['prepared','blocked'].includes(d?.state)||!['account_unverified','fixture_unavailable','fixture_invalid','executor_disabled','comparison_only','service_unverified','synthetic_order_required','synthetic_order_changed','quote_ready'].includes(d.reason)||!Array.isArray(d.vehicles)||d.vehicles.some(v=>!['moto','bike'].includes(v))||d.provider_called!==false||d.dispatch_sent!==false)return reply(503,'unconfirmed');
    return reply(200,d.state,{provider:input.provider,store_id:input.store_id,environment:'sandbox',reason:d.reason,vehicles:d.vehicles,expires_at:d.expires_at??null,provider_called:false,dispatch_sent:false});
   }catch{return reply(403,'forbidden')}
  }
  if(input?.action==='lalamoveEnroll'){
   if(lalamoveEnrollEnabled!==true||typeof authorizePartnerQuote!=='function'||typeof runPartnerQuote!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed,store_id,vehicle'||input.confirmed!==true||!uuid(input.store_id)||!['bike','moto'].includes(input.vehicle))return reply(400,'invalid_request');
   const args={p_store:input.store_id,p_provider:'lalamove'};
   const valid=a=>a?.authorized===true&&a.environment==='sandbox'&&a.provider==='lalamove'&&a.storeId===input.store_id&&uuid(a.receiverId)&&uuid(a.actorId)&&uuid(a.sessionId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0&&typeof a.accountReference==='string';
   let a;try{a=await authorizePartnerQuote(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizePartnerQuote(args,auth);if(!valid(b)||b.actorId!==a.actorId||b.sessionId!==a.sessionId||b.receiverId!==a.receiverId||b.credentialRevision!==a.credentialRevision||b.accountReference!==a.accountReference||JSON.stringify(b.serviceMappings)!==JSON.stringify(a.serviceMappings))throw Error('authorization_changed')};
    const q=await runPartnerQuote({scope:a,recheck,enrollVehicle:input.vehicle});
    if(!uuid(q?.scenario_id)||q.vehicle!==input.vehicle||q.dispatch_sent!==false||!Number.isSafeInteger(q.fee_cents)||q.fee_cents<0||!Number.isFinite(Date.parse(q.expires_at)))return reply(503,'unconfirmed');
    return reply(200,'enrolled',{scenario_id:q.scenario_id,provider:'lalamove',store_id:a.storeId,environment:'sandbox',vehicle:q.vehicle,fee_cents:q.fee_cents,expires_at:q.expires_at,dispatch_sent:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='partnerQuote'){
   if(partnerQuoteEnabled!==true||typeof authorizePartnerQuote!=='function'||typeof runPartnerQuote!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed,provider,store_id'||input.confirmed!==true||!uuid(input.store_id)||!['lalamove','uber-direct'].includes(input.provider))return reply(400,'invalid_request');
   const args={p_store:input.store_id,p_provider:input.provider};
   const valid=a=>a?.authorized===true&&a.environment==='sandbox'&&a.storeId===input.store_id&&a.provider===input.provider&&uuid(a.receiverId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0&&typeof a.accountReference==='string';
   let a;try{a=await authorizePartnerQuote(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizePartnerQuote(args,auth);if(!valid(b)||b.receiverId!==a.receiverId||b.credentialRevision!==a.credentialRevision||b.accountReference!==a.accountReference||JSON.stringify(b.serviceMappings)!==JSON.stringify(a.serviceMappings))throw Error('authorization_changed')};
    const quotes=await runPartnerQuote({scope:a,recheck});
    if(!Array.isArray(quotes)||quotes.length>8||quotes.some(q=>q?.contractible!==false||!Number.isSafeInteger(q.fee_cents)||q.fee_cents<0))return reply(503,'unconfirmed');
    return reply(200,'preview',{provider:a.provider,store_id:a.storeId,environment:'sandbox',credential_revision:a.credentialRevision,quotes,persisted:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(['cancelStore99','reconcileStore99'].includes(input?.action)){
   const reconcile=input.action==='reconcileStore99';
   if((reconcile?storeReconcile99Enabled:storeCancel99Enabled)!==true||typeof authorizeStoreCancel99!=='function'||typeof runStoreCancel99!=='function')return reply(503,'disabled');
   const keys=reconcile?'action,scenario_id,store_id':'action,fee_ack,scenario_id,store_has_package,store_id';
   if(Object.keys(input).sort().join(',')!==keys||!uuid(input.store_id)||!uuid(input.scenario_id)||(!reconcile&&(input.fee_ack!==true||input.store_has_package!==true)))return reply(400,'invalid_request');
   const args={p_store:input.store_id,p_quote:input.scenario_id,p_fee_ack:!reconcile,p_package_at_store:!reconcile,p_reconcile:reconcile};
   const valid=a=>a?.authorized===true&&a.storeId===input.store_id&&a.environment==='sandbox'&&a.scenario_id===input.scenario_id&&a.reconcile===reconcile&&uuid(a.intent_id)&&uuid(a.accountId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0;
   let a;try{a=await authorizeStoreCancel99(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizeStoreCancel99(args,auth);if(!valid(b)||b.intent_id!==a.intent_id||b.accountId!==a.accountId||b.credentialRevision!==a.credentialRevision)throw Error('authorization_changed')};
    const r=await runStoreCancel99({storeId:a.storeId,intentId:a.intent_id,accountId:a.accountId,credentialRevision:a.credentialRevision,reconcile,recheck});
    if(!(reconcile?['checking','unavailable','cancellation_observed']:['cancellation_requested','cancellation_rejected','uncertain']).includes(r?.state)||r.allowNewDispatch!==false)return reply(503,'unconfirmed');
    return reply(200,r.state,{scenario_id:a.scenario_id,store_id:a.storeId,environment:'sandbox',allowNewDispatch:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(['cancel99','reconcile99'].includes(input?.action)){
   const reconcile=input.action==='reconcile99';
   if((reconcile?reconcile99Enabled:cancel99Enabled)!==true||typeof authorizeCancel99!=='function'||typeof runCancel99!=='function')return reply(503,'disabled');
   const keys=reconcile?'action,scenario_id':'action,fee_ack,scenario_id,store_has_package';
   if(Object.keys(input).sort().join(',')!==keys||!uuid(input.scenario_id)||(!reconcile&&(input.fee_ack!==true||input.store_has_package!==true)))return reply(400,'invalid_request');
   const args={p_quote:input.scenario_id,p_fee_ack:!reconcile,p_package_at_store:!reconcile,p_reconcile:reconcile};
   const valid=a=>a?.authorized===true&&a.environment==='sandbox'&&a.scenario_id===input.scenario_id&&a.reconcile===reconcile&&uuid(a.intent_id)&&uuid(a.accountId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0;
   let a;try{a=await authorizeCancel99(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizeCancel99(args,auth);if(!valid(b)||b.intent_id!==a.intent_id||b.accountId!==a.accountId||b.credentialRevision!==a.credentialRevision)throw Error('authorization_changed')};
    const r=await runCancel99({intentId:a.intent_id,accountId:a.accountId,credentialRevision:a.credentialRevision,reconcile,recheck});
    if(!(reconcile?['checking','unavailable','cancellation_observed']:['cancellation_requested','cancellation_rejected','uncertain']).includes(r?.state)||r.allowNewDispatch!==false)return reply(503,'unconfirmed');
    return reply(200,r.state,{scenario_id:a.scenario_id,environment:'sandbox',allowNewDispatch:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='sendStore99'){
   if(storeSend99Enabled!==true||typeof authorizeStoreSend99!=='function'||typeof runStoreSend99!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed,fee_cents,scenario_id,store_id'||input.confirmed!==true||!uuid(input.store_id)||!uuid(input.scenario_id)||!Number.isSafeInteger(input.fee_cents)||input.fee_cents<0)return reply(400,'invalid_request');
   const args={p_store:input.store_id,p_quote:input.scenario_id,p_fee:input.fee_cents,p_confirmed:true};
   const valid=a=>a?.authorized===true&&a.storeId===input.store_id&&a.environment==='sandbox'&&a.scenario_id===input.scenario_id&&a.fee_cents===input.fee_cents&&uuid(a.reservation_id)&&uuid(a.accountId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0;
   let a;try{a=await authorizeStoreSend99(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizeStoreSend99(args,auth);if(!valid(b)||b.reservation_id!==a.reservation_id||b.accountId!==a.accountId||b.credentialRevision!==a.credentialRevision)throw Error('authorization_changed')};
    const result=await runStoreSend99({storeId:a.storeId,scenarioId:a.scenario_id,reservationId:a.reservation_id,accountId:a.accountId,credentialRevision:a.credentialRevision,feeCents:a.fee_cents,recheck});
    if(!['submitted','uncertain'].includes(result?.state))return reply(503,'unconfirmed');
    return reply(200,result.state,{scenario_id:a.scenario_id,store_id:a.storeId,environment:'sandbox'});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='send99'){
   if(send99Enabled!==true||typeof authorizeSend99!=='function'||typeof runSend99!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed,fee_cents,scenario_id'||input.confirmed!==true||!uuid(input.scenario_id)||!Number.isSafeInteger(input.fee_cents)||input.fee_cents<0)return reply(400,'invalid_request');
   const args={p_quote:input.scenario_id,p_fee:input.fee_cents,p_confirmed:true};
   const valid=a=>a?.authorized===true&&a.environment==='sandbox'&&a.scenario_id===input.scenario_id&&a.fee_cents===input.fee_cents&&uuid(a.reservation_id)&&uuid(a.accountId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0;
   let a;try{a=await authorizeSend99(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizeSend99(args,auth);if(!valid(b)||b.reservation_id!==a.reservation_id||b.accountId!==a.accountId||b.credentialRevision!==a.credentialRevision)throw Error('authorization_changed')};
    const result=await runSend99({scenarioId:a.scenario_id,reservationId:a.reservation_id,accountId:a.accountId,credentialRevision:a.credentialRevision,feeCents:a.fee_cents,recheck});
    if(!['submitted','uncertain'].includes(result?.state))return reply(503,'unconfirmed');
    return reply(200,result.state,{scenario_id:a.scenario_id,environment:'sandbox'});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='quoteStore99'){
   if(storeQuote99Enabled!==true||typeof authorizeStoreQuote99!=='function'||typeof runStoreQuote99!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed,store_id'||input.confirmed!==true||!uuid(input.store_id))return reply(400,'invalid_request');
   const args={p_store:input.store_id};
   const valid=a=>a?.authorized===true&&a.environment==='sandbox'&&a.storeId===input.store_id&&uuid(a.accountId)&&uuid(a.actorId)&&uuid(a.sessionId)&&Number.isSafeInteger(a.credentialRevision)&&a.credentialRevision>0;
   let a;try{a=await authorizeStoreQuote99(args,auth)}catch{return reply(403,'forbidden')}
   if(!valid(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const b=await authorizeStoreQuote99(args,auth);if(!valid(b)||b.accountId!==a.accountId||b.credentialRevision!==a.credentialRevision||b.actorId!==a.actorId||b.sessionId!==a.sessionId)throw Error('authorization_changed')};
    const q=await runStoreQuote99({accountId:a.accountId,credentialRevision:a.credentialRevision,storeId:a.storeId,actorId:a.actorId,sessionId:a.sessionId,recheck});
    if(!uuid(q?.quoteId)||q.storeId!==a.storeId||q.environment!=='sandbox'||q.credentialRevision!==a.credentialRevision||!Number.isSafeInteger(q.feeCents)||q.feeCents<0)return reply(503,'unconfirmed');
    return reply(200,'quoted',{scenario_id:q.quoteId,store_id:a.storeId,environment:'sandbox',fee_cents:q.feeCents,credential_revision:q.credentialRevision,dispatch_sent:false,reservation_available:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='quote99'){
   if(quote99Enabled!==true||typeof authorizeQuote99!=='function'||typeof runQuote99!=='function')return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,confirmed'||input.confirmed!==true)return reply(400,'invalid_request');
   let a;try{a=await authorizeQuote99(auth)}catch{return reply(403,'forbidden')}
   const valid=x=>x?.authorized===true&&x.environment==='sandbox'&&uuid(x.accountId)&&Number.isSafeInteger(x.credentialRevision)&&x.credentialRevision>0;
   if(!valid(a))return reply(403,'sandbox_account_unavailable');
   try{
    const recheck=async()=>{const current=await authorizeQuote99(auth);if(!valid(current)||current.accountId!==a.accountId||current.credentialRevision!==a.credentialRevision)throw Error('authorization_changed')};
    const result=await runQuote99({accountId:a.accountId,credentialRevision:a.credentialRevision,recheck});
    if(!uuid(result?.quoteId)||!Number.isSafeInteger(result.feeCents)||result.feeCents<0||result.environment!=='sandbox'||result.credentialRevision!==a.credentialRevision)return reply(503,'unconfirmed');
    return reply(200,'quoted',{scenario_id:result.quoteId,environment:'sandbox',fee_cents:result.feeCents,credential_revision:result.credentialRevision});
   }catch{return reply(503,'unconfirmed')}
  }
  if(input?.action==='cancel'){
   if(cancelEnabled!==true||![authorizeCancel,runCancel].every(f=>typeof f==='function'))return reply(503,'disabled');
   if(Object.keys(input).sort().join(',')!=='action,fee_ack,provider,scenario_id,store_has_package,store_id'||!uuid(input.store_id)||!uuid(input.scenario_id)||!['lalamove','uber-direct'].includes(input.provider)||input.fee_ack!==true||input.store_has_package!==true)return reply(400,'invalid_request');
   const args={p_store:input.store_id,p_provider:input.provider,p_quote:input.scenario_id,p_fee_ack:true,p_store_has_package:true};
   const matches=a=>a?.authorized===true&&a.store_id===input.store_id&&a.scenario_id===input.scenario_id&&a.provider===input.provider&&a.environment==='sandbox'&&uuid(a.intent_id);
   let a;try{a=await authorizeCancel(args,auth)}catch{return reply(403,'forbidden')}
   if(!matches(a))return reply(403,'forbidden');
   try{
    const recheck=async()=>{const current=await authorizeCancel(args,auth);if(!matches(current)||current.intent_id!==a.intent_id)throw Error('authorization_changed')};
    const result=await runCancel({intentId:a.intent_id,recheck});
    if(!['cancellation_requested','cancellation_rejected','uncertain'].includes(result?.state))return reply(503,'unconfirmed');
    return reply(200,result.state,{scenario_id:a.scenario_id,environment:'sandbox',allowNewDispatch:false});
   }catch{return reply(503,'unconfirmed')}
  }
  if(enabled!==true||![authorize,loadFixture,run].every(f=>typeof f==='function'))return reply(503,'disabled');
  if(!input||Object.keys(input).sort().join(',')!=='confirmed,fee_cents,provider,scenario_id,store_id'||!uuid(input.store_id)||!uuid(input.scenario_id)||!['lalamove','uber-direct'].includes(input.provider)||!Number.isSafeInteger(input.fee_cents)||input.fee_cents<0||input.confirmed!==true)return reply(400,'invalid_request');
  const args={p_store:input.store_id,p_provider:input.provider,p_quote:input.scenario_id,p_fee:input.fee_cents,p_confirmed:true};
  const matches=a=>a?.authorized===true&&a.store_id===input.store_id&&a.scenario_id===input.scenario_id&&a.provider===input.provider&&a.environment==='sandbox'&&a.fee_cents===input.fee_cents&&uuid(a.reservation_id);
  let a;try{a=await authorize(args,auth)}catch{return reply(403,'forbidden')}
  if(!matches(a))return reply(403,'forbidden');
  try{
   const fixture=await loadFixture(a.scenario_id,a.provider,a.store_id,a.reservation_id);
   if(!fixture)return reply(503,'fixture_unavailable');
   const recheck=async()=>{const current=await authorize(args,auth);if(!matches(current)||current.reservation_id!==a.reservation_id)throw Error('authorization_changed')};
   const result=await run({reservationId:a.reservation_id,fixture,recheck});
   if(!['submitted','uncertain'].includes(result?.state))return reply(503,'unconfirmed');
   return reply(200,result.state,{scenario_id:a.scenario_id,environment:'sandbox'});
  }catch{return reply(503,'unconfirmed')}
 };
}
