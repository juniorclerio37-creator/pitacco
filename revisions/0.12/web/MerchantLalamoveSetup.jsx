import React,{useEffect,useRef,useState} from 'react';
export default function MerchantLalamoveSetup(props){
 const [environment,setEnvironment]=useState(props.sandboxOnly?'sandbox':'production');
 const [busy,setBusy]=useState(false);
 return <section aria-label="Ambiente Lalamove"><label>Ambiente<select value={environment} disabled={busy||props.sandboxOnly} onChange={e=>setEnvironment(e.target.value)}>{!props.sandboxOnly&&<option value="production">Produção</option>}<option value="sandbox">Teste</option></select></label><LalamoveEnvironmentSetup key={props.storeId+':'+environment} {...props} environment={environment} onBusy={setBusy}/></section>;
}
function LalamoveEnvironmentSetup({client,storeId,onChanged,environment,onBusy}){
 const [status,setStatus]=useState(null),[message,setMessage]=useState(''),[busy,setBusy]=useState(false),[confirmed,setConfirmed]=useState(false);
 const [registration,setRegistration]=useState(null),[webhookConsent,setWebhookConsent]=useState(false),[refreshing,setRefreshing]=useState(false);
 const form=useRef(null),live=useRef(false),running=useRef(false),generation=useRef(0);
 async function refresh(){
  const seq=++generation.current;setRefreshing(true);setRegistration(null);
  try{
   const [r,w]=await Promise.all([
    client.rpc('pitacco_lalamove_merchant_setup_status',{p_store:storeId,p_environment:environment}),
    client.rpc('pitacco_lalamove_webhook_registration_status',{p_store:storeId,p_environment:environment})
   ]);
   if(!live.current||seq!==generation.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data.revision)){setStatus(null);setMessage('Configuração indisponível neste ambiente.');return}
   setStatus(r.data);
   if(!w.error&&w.data?.configured===true&&w.data.revision===r.data.revision&&['not_registered','registering','registered','uncertain'].includes(w.data.registration_state)&&typeof w.data.events_verified==='boolean'&&typeof w.data.can_register==='boolean')setRegistration(w.data);
  }catch{if(live.current&&seq===generation.current){setStatus(null);setRegistration(null);setMessage('Não foi possível consultar a conexão.');}}
  finally{if(live.current&&seq===generation.current)setRefreshing(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false;generation.current++;form.current?.reset()}},[client,storeId,environment]);
 async function save(e){
  e.preventDefault();if(running.current||refreshing||!confirmed||!status?.setup_available||status.configured)return;
  const fields=new FormData(e.currentTarget);
  const body={store_id:storeId,environment,expected_revision:0,confirmed:true,fields:{api_key:String(fields.get('api_key')||''),api_secret:String(fields.get('api_secret')||'')}};
  e.currentTarget.reset();setConfirmed(false);setMessage('');running.current=true;setBusy(true);onBusy(true);
  try{
   const r=await client.functions.invoke('integration-lalamove-merchant-setup',{body});
   if(!live.current)return;
   if(r.error||r.data?.authenticated!==true||r.data?.configured!==true||r.data?.environment!==environment){setMessage('Não foi possível confirmar a conexão. Confira as credenciais e atualize a situação.');return}
   setMessage('Autenticação confirmada. Credenciais armazenadas com segurança. Webhook e contratação ainda pendentes.');
   await refresh();onChanged?.();
  }catch{if(live.current)setMessage('Gravação não confirmada. Atualize antes de tentar novamente.')}
  finally{body.fields.api_key='';body.fields.api_secret='';running.current=false;if(live.current){setBusy(false);onBusy(false)}}
 }
 async function registerWebhook(){
  if(running.current||refreshing||environment!=='sandbox'||!webhookConsent||!registration?.can_register||registration.registration_state!=='not_registered'||registration.revision!==status?.revision)return;
  running.current=true;setBusy(true);onBusy(true);setWebhookConsent(false);setMessage('');
  try{
   const r=await client.functions.invoke('integration-lalamove-merchant-registration',{body:{store_id:storeId,revision:registration.revision,confirmed:true}});
   if(!live.current)return;
   if(r.error||r.data?.registration_state!=='registered'||r.data?.dispatch_enabled!==false)setMessage('Registro não confirmado. Consulte a situação antes de uma nova tentativa.');
   else setMessage('Webhook de teste registrado. O recebimento de eventos autênticos será confirmado separadamente.');
  }catch{if(live.current)setMessage('Registro não confirmado. Consulte a situação antes de uma nova tentativa.')}
  finally{running.current=false;if(live.current){await refresh();if(live.current){setBusy(false);onBusy(false);onChanged?.()}}}
 }
 const registrationLabels={not_registered:'Não registrado',registering:'Registrando',registered:'Registrado',uncertain:'Resultado não confirmado'};
 return <section className="mih-detail" aria-label="Configuração Lalamove">
  <h4>Conecte sua própria conta Lalamove</h4><p>Os custos das entregas pertencem à sua conta. O Pitacco não utiliza uma carteira compartilhada.</p>
  <details><summary>Como obter as credenciais?</summary><ol><li>Crie sua conta corporativa Lalamove.</li><li>Acesse o <a href="https://partnerportal.lalamove.com/login" target="_blank" rel="noopener noreferrer">Portal de Parceiros</a>.</li><li>Confira o saldo e obtenha as chaves do ambiente escolhido.</li><li>Informe as chaves neste formulário protegido.</li></ol></details>
  <p>{status?.configured?'Credenciais cadastradas':'Conexão não confirmada'} · {environment==='production'?'Produção':'Teste'}</p>
  <p><strong>Modais na cotação:</strong> bicicleta e moto até 3 km; somente moto acima de 3 km até 7 km, conforme a disponibilidade do parceiro. Não é necessário definir um veículo fixo.</p>
  {status?.configured&&<section className="mih-detail" aria-label="Webhook Lalamove">
   <h4>Notificações de entrega</h4>
   <p>Registro: {registration?registrationLabels[registration.registration_state]:'Situação não confirmada'}</p>
   <p>Eventos autênticos: {registration?.events_verified?'Recebimento verificado':'Aguardando confirmação'} · Contratação: {status.dispatch_enabled?'Disponível':'Não liberada'}</p>
   {environment==='production'?<p>Registro de produção depende da validação técnica.</p>:registration?.can_register&&registration.registration_state==='not_registered'?<>
    <p>Use uma conta de teste exclusiva do Pitacco. O registro pode substituir o endereço de webhook já configurado nessa conta.</p>
    <label><input type="checkbox" checked={webhookConsent} disabled={busy||refreshing} onChange={e=>setWebhookConsent(e.target.checked)}/> Autorizo o Pitacco a registrar ou substituir o webhook desta conta de teste.</label>
    <button type="button" disabled={busy||refreshing||!webhookConsent} onClick={()=>void registerWebhook()}>{busy?'Configurando…':'Configurar webhook de teste'}</button>
   </>:registration?.registration_state==='uncertain'?<p>O endereço pode ter sido alterado na Lalamove. Confira a situação com o suporte antes de repetir o registro.</p>:null}
  </section>}
  {status?.setup_available&&!status.configured&&<form ref={form} autoComplete="off" onSubmit={save}>
   <label>API Key<input required name="api_key" autoComplete="off" maxLength={2048} disabled={busy} placeholder={environment==='production'?'pk_prod_…':'pk_test_…'}/></label>
   <label>API Secret<input required name="api_secret" type="password" autoComplete="new-password" maxLength={2048} disabled={busy} placeholder={environment==='production'?'sk_prod_…':'sk_test_…'}/></label>
   <label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={busy}/> Autorizo a verificação e o armazenamento das credenciais desta conta.</label>
   <button type="submit" disabled={!confirmed||busy||refreshing}>{busy?'Validando…':'Testar e salvar'}</button>
  </form>}
  {!status?.setup_available&&<p>A configuração depende da liberação técnica pelo Control Center.</p>}
  <button type="button" className="secondary" onClick={()=>void refresh()} disabled={busy||refreshing}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
