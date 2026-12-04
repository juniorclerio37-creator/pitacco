// Read-only preflight against existing protected server APIs. No new dispatch,
// test fixture enrollment, credential writes or commercial approval.
export const preflightProviders=['uber-direct','99entrega','lalamove','ifood-shipping'];
const state=(key,status,detail)=>({key,status,detail});
const revision=v=>Number.isSafeInteger(v)&&v>0;
const count=v=>Number.isSafeInteger(v)&&v>=0;
export async function runDeliveryPreflight(provider,{rpc,invoke,storeId=null}){
 if(!preflightProviders.includes(provider))throw Error('unsupported_provider');
 const safe=async(fn)=>{try{const r=await fn();return r?.error?null:r?.data??null}catch{return null}};
 const release=await safe(()=>rpc('pitacco_owner_integration_catalog'));
 const row=Array.isArray(release)?release.find(x=>x.provider===provider):null;
 const releaseKnown=row&&['connector_ready','production_approved','platform_enabled'].every(k=>typeof row[k]==='boolean');
 const steps=[];
 if(provider==='ifood-shipping'){
  steps.push(state('credentials','manual','Use o vínculo de teste e a ferramenta Shipping da loja de homologação.'));
  steps.push(state('authentication','manual','A ferramenta Shipping consulta a conta de teste selecionada.'));
  steps.push(state('environment','manual','Selecione o estabelecimento e a conta de homologação iFood.'));
  steps.push(state('webhook','manual','Use os eventos oficiais já recebidos pelo iFood; verifique a entrega de teste.'));
 }else{
  const is99=provider==='99entrega';
  const readVault=()=>safe(()=>is99?rpc('pitacco_99entrega_vault_status'):rpc('pitacco_partner_vault_status',{p_provider:provider}));
  const before=await readVault();
  const configured=before?.configured===true&&revision(before.revision);
  steps.push(state('credentials',configured?'passed':before?.configured===false?'pending':'unavailable',configured?'Cofre de teste configurado, revisão '+before.revision:before?.configured===false?'Informe as credenciais no cofre acima.':'Não foi possível consultar o cofre.'));
  let probe=null,confirmed=false;
  if(configured){
   probe=await safe(()=>invoke('integration-vault-pilot',{body:{action:is99?'retest_99entrega_sandbox':'retest_partner_sandbox',...(is99?{}:{provider}),expected_revision:before.revision}}));
   const after=await readVault();
   confirmed=probe?.authenticated===true&&probe?.configured===true&&probe.revision===before.revision&&(is99||probe.provider===provider)&&after?.configured===true&&after.revision===before.revision;
  }
  steps.push(state('authentication',confirmed?'passed':configured?'unavailable':'pending',confirmed?'Autenticação confirmada nesta execução e revisão.':configured?'Autenticação não confirmada ou revisão alterada.':'Cadastre as credenciais antes de testar.'));
  steps.push(state('environment',confirmed&&probe.environment_verified===true?'passed':'pending',confirmed&&probe.environment_verified===true?'Ambiente de teste confirmado pelo conector.':'Token válido não prova ambiente nem titularidade da conta.'));
  const inbox=await safe(()=>is99?rpc('pitacco_99entrega_inbox_diagnostics'):rpc('pitacco_partner_inbox_diagnostics',{p_provider:provider}));
  const valid=inbox&&count(inbox.verified_accounts)&&count(inbox.received_24h)&&count(inbox.pending);
  steps.push(state('webhook',valid?'observed':'unavailable',valid?inbox.verified_accounts+' conta(s) no monitor · '+inbox.received_24h+' evento(s) em 24 h · '+inbox.pending+' pendente(s). Falta confirmar o vínculo com este cenário.':'Monitor indisponível.'));
 }
 for(const [key,detail] of [['quote','Cotação real de teste vinculada à conta e ao cenário sintético.'],['dispatch','Solicitação de teste com autorização única, sem cliente real.'],['tracking','Consulta oficial da entrega e evento correspondente.'],['cancel','Cancelamento antes da coleta e confirmação do encerramento/custo.']])steps.push(state(key,'pending',detail));
 steps.push(state('approval',releaseKnown?(row.production_approved&&row.connector_ready?'recorded':'pending'):'unavailable',releaseKnown&&row.production_approved&&row.connector_ready?'Aprovação consta no registro comercial; não é resultado desta execução.':'Aprovação técnica e comercial ainda precisa ser confirmada.'));
 // Historical evidence is independent of the global vault probe and is
 // presented per scenario, never combined across accounts or used as approval.
 let scenarios=null;
 {
  const raw=await safe(()=>rpc('pitacco_owner_delivery_sandbox_evidence',{p_provider:provider}));
  const legacy=['99entrega','ifood-shipping'].includes(provider);
  if(Array.isArray(raw)&&raw.length<=10&&raw.every(x=>x?.provider===provider&&x.environment==='sandbox'&&typeof x.scenario_id==='string'&&(legacy?Number.isFinite(Date.parse(x.expires_at))&&x.cancellation_recorded===false&&((x.credential_revision===null&&x.current_credential===null)||(provider==='99entrega'&&Number.isFinite(Date.parse(x.quoted_at))&&revision(x.credential_revision)&&typeof x.current_credential==='boolean')):Number.isFinite(Date.parse(x.quoted_at))&&revision(x.credential_revision)&&typeof x.current_credential==='boolean')&&['dispatch_recorded','tracking_recorded','cancellation_recorded','cancellation_observed'].every(k=>typeof x[k]==='boolean')&&(!x.tracking_recorded||x.dispatch_recorded)&&(!x.cancellation_observed||x.tracking_recorded)&&(!x.cancellation_recorded||x.cancellation_observed))){
   scenarios=raw.map(({scenario_id,quoted_at,expires_at,credential_revision,current_credential,dispatch_recorded,tracking_recorded,cancellation_observed,cancellation_recorded,reservation_state,scenario_window_open,approval_expires_at,store_id,fee_cents,cancel_available,cancel_state,reconcile_available})=>({scenario_id,quoted_at,expires_at,credential_revision,current_credential,dispatch_recorded,tracking_recorded,cancellation_observed,cancellation_recorded,
    reservation_state:['not_reserved','reserved','sending','submitted','uncertain','released'].includes(reservation_state)?reservation_state:null,
    scenario_window_open:typeof scenario_window_open==='boolean'?scenario_window_open:null,
    approval_expires_at:Number.isFinite(Date.parse(approval_expires_at))?approval_expires_at:null,
    reconcile_available:reconcile_available===true,cancel_available:cancel_available===true,cancel_state:typeof cancel_state==='string'?cancel_state:null,
    store_id:typeof store_id==='string'?store_id:null,fee_cents:Number.isSafeInteger(fee_cents)&&fee_cents>=0?fee_cents:null}));
  }
 }
 // Selected merchant credentials are distinct from the global vault.
 // Consult existing setup/status RPCs; do not rerun merchant credential writes.
 let merchant=null;
 if(['uber-direct','lalamove'].includes(provider)&&typeof storeId==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(storeId)){
  const isUber=provider==='uber-direct',args={p_store:storeId,p_environment:'sandbox'};
  const setup=await safe(()=>rpc(isUber?'pitacco_uber_merchant_status':'pitacco_lalamove_merchant_setup_status',args));
  const webhook=await safe(()=>rpc(isUber?'pitacco_uber_merchant_webhook_status':'pitacco_lalamove_webhook_registration_status',args));
  const configured=setup?.configured===true&&revision(setup.revision);
  const linked=configured&&webhook?.configured===true&&webhook.revision===setup.revision;
  merchant={storeId,configured:configured?true:setup?.configured===false?false:null,revision:configured?setup.revision:null,
   receiverPrepared:linked?(isUber?webhook.receiver_enabled===true:webhook.registration_state==='registered'):null,
   eventsVerified:linked?webhook.events_verified===true:null};
 }
 return {provider,storeId,steps,scenarios,merchant,releaseAvailable:releaseKnown?row.platform_enabled:null,fullHomologation:false};
}

const isUuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
function canUseSandboxScenario(report,scenario,storeId,state){
 return !!(report&&['lalamove','uber-direct'].includes(report.provider)&&isUuid(storeId)&&report.merchant?.storeId===storeId&&report.merchant.configured===true&&report.merchant.eventsVerified===true&&report.merchant.receiverPrepared===true&&scenario&&report.scenarios?.includes(scenario)&&scenario.store_id===storeId&&isUuid(scenario.scenario_id)&&scenario.current_credential===true&&scenario.credential_revision===report.merchant.revision&&scenario.scenario_window_open===true&&scenario.reservation_state===state&&Number.isSafeInteger(scenario.fee_cents)&&scenario.fee_cents>=0);
}
export function canPrepareSandboxReservation(report,scenario,storeId){return canUseSandboxScenario(report,scenario,storeId,'not_reserved')}
export function canSendSandboxReservation(report,scenario,storeId){return canUseSandboxScenario(report,scenario,storeId,'reserved')}
export async function sendSandboxReservation(report,scenario,storeId,{invoke,confirmed=false}={}){
 if(confirmed!==true||!canSendSandboxReservation(report,scenario,storeId)||typeof invoke!=='function')throw Error('send_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{store_id:storeId,provider:report.provider,scenario_id:scenario.scenario_id,fee_cents:scenario.fee_cents,confirmed:true}});
 if(r?.error||r.data?.scenario_id!==scenario.scenario_id||r.data?.environment!=='sandbox'||!['submitted','uncertain'].includes(r.data.state))throw Error('send_unconfirmed');
 return r.data;
}
export async function prepareSandboxReservation(report,scenario,storeId,{rpc,confirmed=false}={}){
 if(confirmed!==true||!canPrepareSandboxReservation(report,scenario,storeId)||typeof rpc!=='function')throw Error('reservation_not_authorized');
 const result=await rpc('pitacco_owner_delivery_sandbox_reserve',{p_store:storeId,p_provider:report.provider,p_quote:scenario.scenario_id,p_fee:scenario.fee_cents,p_confirmed:true});
 const d=result?.data;
 if(result?.error||d?.scenario_id!==scenario.scenario_id||d.store_id!==storeId||d.provider!==report.provider||d.environment!=='sandbox'||d.state!=='reserved'||d.provider_called!==false||d.fee_cents!==scenario.fee_cents||!isUuid(d.reservation_id))throw Error('reservation_unconfirmed');
 return d;
}

export function canCancelSandboxScenario(report,s,storeId){
 return !!(report&&['lalamove','uber-direct'].includes(report.provider)&&isUuid(storeId)&&report.merchant?.storeId===storeId&&report.merchant.configured===true&&report.merchant.eventsVerified===true&&report.merchant.receiverPrepared===true&&s&&report.scenarios?.includes(s)&&s.store_id===storeId&&isUuid(s.scenario_id)&&s.current_credential===true&&s.credential_revision===report.merchant.revision&&s.reservation_state==='submitted'&&s.cancel_available===true&&s.cancel_state===null);
}
export async function cancelSandboxScenario(report,s,storeId,{invoke,feeAck=false,storeHasPackage=false}={}){
 if(feeAck!==true||storeHasPackage!==true||!canCancelSandboxScenario(report,s,storeId)||typeof invoke!=='function')throw Error('cancel_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'cancel',store_id:storeId,provider:report.provider,scenario_id:s.scenario_id,fee_ack:true,store_has_package:true}});
 if(r?.error||r.data?.scenario_id!==s.scenario_id||r.data.environment!=='sandbox'||r.data.allowNewDispatch!==false||!['cancellation_requested','cancellation_rejected','uncertain'].includes(r.data.state))throw Error('cancel_unconfirmed');
 return r.data;
}

export async function quote99Sandbox({invoke,confirmed=false}={}){
 if(confirmed!==true||typeof invoke!=='function')throw Error('quote_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'quote99',confirmed:true}}),d=r?.data;
 if(r?.error||d?.state!=='quoted'||d.environment!=='sandbox'||!isUuid(d.scenario_id)||!Number.isSafeInteger(d.fee_cents)||d.fee_cents<0||!revision(d.credential_revision))throw Error('quote_unconfirmed');
 return d;
}

export function canUse99Scenario(report,s,state,now=Date.now()){
 return !!(report?.provider==='99entrega'&&report.scenarios?.includes(s)&&s.store_id==null&&isUuid(s?.scenario_id)&&s.current_credential===true&&revision(s.credential_revision)&&Number.isFinite(Date.parse(s.quoted_at))&&Date.parse(s.expires_at)>now&&s.reservation_state===state&&Number.isSafeInteger(s.fee_cents)&&s.fee_cents>=0);
}
export async function reserve99Scenario(report,s,{rpc,confirmed=false}={}){
 if(confirmed!==true||!canUse99Scenario(report,s,'not_reserved')||typeof rpc!=='function')throw Error('reservation_not_authorized');
 const r=await rpc('pitacco_owner_99entrega_reserve',{p_quote:s.scenario_id,p_fee:s.fee_cents,p_confirmed:true}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.environment!=='sandbox'||d.state!=='reserved'||d.provider_called!==false||d.fee_cents!==s.fee_cents)throw Error('reservation_unconfirmed');
 return d;
}
export async function send99Scenario(report,s,{invoke,confirmed=false}={}){
 if(confirmed!==true||!canUse99Scenario(report,s,'reserved')||typeof invoke!=='function')throw Error('send_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'send99',scenario_id:s.scenario_id,fee_cents:s.fee_cents,confirmed:true}}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.environment!=='sandbox'||!['submitted','uncertain'].includes(d.state))throw Error('send_unconfirmed');
 return d;
}

export function canCancel99Scenario(report,s,reconcile=false){
 return !!(report?.provider==='99entrega'&&report.scenarios?.includes(s)&&s.store_id==null&&isUuid(s?.scenario_id)&&s.current_credential===true&&revision(s.credential_revision)&&Number.isFinite(Date.parse(s.quoted_at))&&s.reservation_state==='submitted'&&(reconcile?s.reconcile_available===true&&!s.cancellation_observed:s.cancel_available===true&&s.cancel_state===null));
}
export async function cancel99Scenario(report,s,{invoke,reconcile=false,feeAck=false,storeHasPackage=false}={}){
 if(!canCancel99Scenario(report,s,reconcile)||typeof invoke!=='function'||(!reconcile&&(feeAck!==true||storeHasPackage!==true)))throw Error('cancel_not_authorized');
 const body=reconcile?{action:'reconcile99',scenario_id:s.scenario_id}:{action:'cancel99',scenario_id:s.scenario_id,fee_ack:true,store_has_package:true};
 const r=await invoke('integration-delivery-sandbox-send',{body}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.environment!=='sandbox'||d.allowNewDispatch!==false||!(reconcile?['checking','unavailable','cancellation_observed']:['cancellation_requested','cancellation_rejected','uncertain']).includes(d.state))throw Error('cancel_unconfirmed');
 return d;
}

export async function previewPartnerSandboxQuote(provider,storeId,{invoke,confirmed=false,now=Date.now()}={}){
 if(!['lalamove','uber-direct'].includes(provider)||!isUuid(storeId)||confirmed!==true||typeof invoke!=='function')throw Error('quote_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'partnerQuote',provider,store_id:storeId,confirmed:true}}),d=r?.data;
 if(r?.error||d?.state!=='preview'||d.provider!==provider||d.store_id!==storeId||d.environment!=='sandbox'||!revision(d.credential_revision)||d.persisted!==false||!Array.isArray(d.quotes)||d.quotes.length>8||d.quotes.some(q=>q?.contractible!==false||!Number.isSafeInteger(q.fee_cents)||q.fee_cents<0||!Number.isFinite(Date.parse(q.expires_at))||Date.parse(q.expires_at)<=now||(provider==='uber-direct'?(q.distance_meters!==null||q.vehicle!==null):(!['bike','moto'].includes(q.vehicle)||!Number.isSafeInteger(q.distance_meters)||q.distance_meters<1||q.distance_meters>(q.vehicle==='bike'?3000:7000)))))throw Error('quote_unconfirmed');
 return d;
}

export async function enrollLalamoveSandboxQuote(storeId,vehicle,{invoke,confirmed=false,now=Date.now()}={}){
 if(!isUuid(storeId)||!['bike','moto'].includes(vehicle)||confirmed!==true||typeof invoke!=='function')throw Error('enrollment_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'lalamoveEnroll',store_id:storeId,vehicle,confirmed:true}}),d=r?.data;
 if(r?.error||d?.state!=='enrolled'||!isUuid(d.scenario_id)||d.provider!=='lalamove'||d.store_id!==storeId||d.environment!=='sandbox'||d.vehicle!==vehicle||d.dispatch_sent!==false||!Number.isSafeInteger(d.fee_cents)||d.fee_cents<0||!Number.isFinite(Date.parse(d.expires_at))||Date.parse(d.expires_at)<=now)throw Error('enrollment_unconfirmed');
 return d;
}

export async function quoteStore99Sandbox(storeId,{invoke,confirmed=false}={}){
 if(!isUuid(storeId)||confirmed!==true||typeof invoke!=='function')throw Error('quote_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'quoteStore99',store_id:storeId,confirmed:true}}),d=r?.data;
 if(r?.error||d?.state!=='quoted'||d.store_id!==storeId||d.environment!=='sandbox'||!isUuid(d.scenario_id)||!Number.isSafeInteger(d.fee_cents)||d.fee_cents<0||!revision(d.credential_revision)||d.dispatch_sent!==false||d.reservation_available!==false)throw Error('quote_unconfirmed');
 return d;
}

export function canUseStore99Scenario(report,s,storeId,state,now=Date.now()){
 return !!(report?.provider==='99entrega'&&isUuid(storeId)&&report.storeId===storeId&&report.scenarios?.includes(s)&&s.store_id===storeId&&isUuid(s.scenario_id)&&s.current_credential===true&&revision(s.credential_revision)&&Number.isFinite(Date.parse(s.quoted_at))&&Date.parse(s.expires_at)>now&&s.reservation_state===state&&Number.isSafeInteger(s.fee_cents)&&s.fee_cents>=0);
}
export async function reserveStore99Scenario(report,s,storeId,{rpc,confirmed=false}={}){
 if(confirmed!==true||!canUseStore99Scenario(report,s,storeId,'not_reserved')||typeof rpc!=='function')throw Error('reservation_not_authorized');
 const r=await rpc('pitacco_owner_99entrega_store_reserve',{p_store:storeId,p_quote:s.scenario_id,p_fee:s.fee_cents,p_confirmed:true}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.storeId!==storeId||d.environment!=='sandbox'||d.state!=='reserved'||d.provider_called!==false||d.fee_cents!==s.fee_cents)throw Error('reservation_unconfirmed');
 return d;
}
export async function sendStore99Scenario(report,s,storeId,{invoke,confirmed=false}={}){
 if(confirmed!==true||!canUseStore99Scenario(report,s,storeId,'reserved')||typeof invoke!=='function')throw Error('send_not_authorized');
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'sendStore99',store_id:storeId,scenario_id:s.scenario_id,fee_cents:s.fee_cents,confirmed:true}}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.store_id!==storeId||d.environment!=='sandbox'||!['submitted','uncertain'].includes(d.state))throw Error('send_unconfirmed');
 return d;
}

export function canCancelStore99Scenario(report,s,storeId,reconcile=false){
 return !!(report?.provider==='99entrega'&&isUuid(storeId)&&report.storeId===storeId&&report.scenarios?.includes(s)&&s.store_id===storeId&&isUuid(s.scenario_id)&&s.current_credential===true&&revision(s.credential_revision)&&Number.isFinite(Date.parse(s.quoted_at))&&s.reservation_state==='submitted'&&(reconcile?s.reconcile_available===true&&!s.cancellation_observed:s.cancel_available===true&&s.cancel_state===null));
}
export async function cancelStore99Scenario(report,s,storeId,{invoke,reconcile=false,feeAck=false,storeHasPackage=false}={}){
 if(!canCancelStore99Scenario(report,s,storeId,reconcile)||typeof invoke!=='function'||(!reconcile&&(feeAck!==true||storeHasPackage!==true)))throw Error('cancel_not_authorized');
 const body=reconcile?{action:'reconcileStore99',store_id:storeId,scenario_id:s.scenario_id}:{action:'cancelStore99',store_id:storeId,scenario_id:s.scenario_id,fee_ack:true,store_has_package:true};
 const r=await invoke('integration-delivery-sandbox-send',{body}),d=r?.data;
 if(r?.error||d?.scenario_id!==s.scenario_id||d.store_id!==storeId||d.environment!=='sandbox'||d.allowNewDispatch!==false||!(reconcile?['checking','unavailable','cancellation_observed']:['cancellation_requested','cancellation_rejected','uncertain']).includes(d.state))throw Error('cancel_unconfirmed');
 return d;
}

export async function prepareDeliveryScenario(provider,storeId,{invoke}={}){
 if(!preflightProviders.includes(provider)||!isUuid(storeId)||typeof invoke!=='function')throw Error('invalid_scope');
 if(provider==='ifood-shipping'){
  const r=await invoke('ifood-shipping',{body:{action:'status',store_id:storeId}}),d=r?.data;
  if(r?.error||d?.environment!=='test'||!Array.isArray(d.orders))throw Error('preparation_unconfirmed');
  return {state:d.orders.length===1?'prepared':'blocked',reason:d.orders.length===1?'ifood_order_ready':d.orders.length?'ifood_select_order':'ifood_order_required',vehicles:[],provider_called:false,dispatch_sent:false};
 }
 const r=await invoke('integration-delivery-sandbox-send',{body:{action:'prepareScenario',provider,store_id:storeId}}),d=r?.data;
 if(r?.error||!['prepared','blocked'].includes(d?.state)||d.provider!==provider||d.store_id!==storeId||d.environment!=='sandbox'||typeof d.reason!=='string'||!Array.isArray(d.vehicles)||d.vehicles.some(x=>!['moto','bike'].includes(x))||d.provider_called!==false||d.dispatch_sent!==false)throw Error('preparation_unconfirmed');
 return d;
}
