// Read-only preflight against existing protected server APIs. No new dispatch,
// test fixture enrollment, credential writes or commercial approval.
export const preflightProviders=['uber-direct','99entrega','lalamove','ifood-shipping'];
const state=(key,status,detail)=>({key,status,detail});
const revision=v=>Number.isSafeInteger(v)&&v>0;
const count=v=>Number.isSafeInteger(v)&&v>=0;
export async function runDeliveryPreflight(provider,{rpc,invoke}){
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
  if(Array.isArray(raw)&&raw.length<=10&&raw.every(x=>x?.provider===provider&&x.environment==='sandbox'&&typeof x.scenario_id==='string'&&(legacy?Number.isFinite(Date.parse(x.expires_at))&&x.credential_revision===null&&x.current_credential===null&&x.cancellation_recorded===false:Number.isFinite(Date.parse(x.quoted_at))&&revision(x.credential_revision)&&typeof x.current_credential==='boolean')&&['dispatch_recorded','tracking_recorded','cancellation_recorded','cancellation_observed'].every(k=>typeof x[k]==='boolean')&&(!x.tracking_recorded||x.dispatch_recorded)&&(!x.cancellation_observed||x.tracking_recorded)&&(!x.cancellation_recorded||x.cancellation_observed))){
   scenarios=raw.map(({scenario_id,quoted_at,expires_at,credential_revision,current_credential,dispatch_recorded,tracking_recorded,cancellation_observed,cancellation_recorded})=>({scenario_id,quoted_at,expires_at,credential_revision,current_credential,dispatch_recorded,tracking_recorded,cancellation_observed,cancellation_recorded}));
  }
 }
 return {provider,steps,scenarios,releaseAvailable:releaseKnown?row.platform_enabled:null,fullHomologation:false};
}
