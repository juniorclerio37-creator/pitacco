import React,{useEffect,useRef,useState} from 'react';
export default function MerchantUberSetup(props){
 const [environment,setEnvironment]=useState(props.sandboxOnly?'sandbox':'production'),[busy,setBusy]=useState(false);
 return <section aria-label="Ambiente Uber Direct"><label>Ambiente<select value={environment} disabled={busy||props.sandboxOnly} onChange={e=>setEnvironment(e.target.value)}>{!props.sandboxOnly&&<option value="production">Produção</option>}<option value="sandbox">Teste</option></select></label><UberEnvironment key={props.storeId+':'+environment} {...props} environment={environment} onBusy={setBusy}/></section>;
}
function UberEnvironment({client,storeId,environment,onChanged,onBusy}){
 const [status,setStatus]=useState(null),[message,setMessage]=useState(''),[busy,setBusy]=useState(false),[refreshing,setRefreshing]=useState(false),[confirmed,setConfirmed]=useState(false);
 const [webhook,setWebhook]=useState(null),[consent,setConsent]=useState(false);
 const live=useRef(false),generation=useRef(0),running=useRef(false),form=useRef(null);
 async function refresh(){
  const seq=++generation.current;setRefreshing(true);setStatus(null);setWebhook(null);
  try{
   const [r,w]=await Promise.all([client.rpc('pitacco_uber_merchant_status',{p_store:storeId,p_environment:environment}),client.rpc('pitacco_uber_merchant_webhook_status',{p_store:storeId,p_environment:environment})]);
   if(!live.current||seq!==generation.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data.revision)||typeof r.data.setup_available!=='boolean')throw Error('unconfirmed');
   setStatus(r.data);
   if(!w.error&&w.data?.configured===true&&w.data.revision===r.data.revision&&typeof w.data.receiver_enabled==='boolean'&&typeof w.data.events_verified==='boolean'&&typeof w.data.can_enable==='boolean')setWebhook(w.data);
  }catch{if(live.current&&seq===generation.current)setMessage('Não foi possível consultar a conexão.')}
  finally{if(live.current&&seq===generation.current)setRefreshing(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false;generation.current++;form.current?.reset()}},[client,storeId,environment]);
 async function save(e){
  e.preventDefault();if(running.current||refreshing||!confirmed||!status?.setup_available||status.configured)return;
  const data=new FormData(e.currentTarget),fields=Object.fromEntries(['customer_id','client_id','client_secret','webhook_signing_key'].map(k=>[k,String(data.get(k)||'').trim()]));
  e.currentTarget.reset();setConfirmed(false);setMessage('');running.current=true;setBusy(true);onBusy(true);
  try{
   const r=await client.functions.invoke('integration-uber-merchant-setup',{body:{store_id:storeId,environment,confirmed:true,fields}});
   if(!live.current)return;
   if(r.error||r.data?.configured!==true||r.data?.account_verified!==true||r.data?.environment!==environment||r.data?.dispatch_enabled!==false)setMessage('Conexão não confirmada. Confira as credenciais e atualize a situação.');
   else setMessage('Acesso à conta confirmado. Credenciais e token armazenados com segurança. Ambiente e webhook ainda precisam de validação.');
  }catch{if(live.current)setMessage('Gravação não confirmada. Atualize a situação antes de tentar novamente.')}
  finally{for(const k of Object.keys(fields))fields[k]='';running.current=false;if(live.current){await refresh();if(live.current){setBusy(false);onBusy(false);onChanged?.()}}}
 }
 async function enableWebhook(){
  if(running.current||refreshing||environment!=='sandbox'||!consent||!webhook?.can_enable||webhook.receiver_enabled||webhook.revision!==status?.revision)return;
  running.current=true;setBusy(true);onBusy(true);setConsent(false);setMessage('');
  try{
   const r=await client.rpc('pitacco_uber_merchant_webhook_enable',{p_store:storeId,p_revision:webhook.revision,p_confirmed:true});
   if(!live.current)return;
   if(r.error||r.data?.receiver_enabled!==true)setMessage('Preparação não confirmada. Atualize a situação.');
   else setMessage('Endereço preparado. Cadastre-o no painel da Uber quando o receptor de teste estiver publicado.');
  }catch{if(live.current)setMessage('Preparação não confirmada. Atualize a situação.')}
  finally{running.current=false;if(live.current){await refresh();if(live.current){setBusy(false);onBusy(false);onChanged?.()}}}
 }
 return <section className="mih-detail" aria-label="Configuração Uber Direct">
  <h4>Conecte sua própria conta Uber Direct</h4><p>As entregas serão cobradas na conta da sua loja, sem carteira compartilhada do Pitacco.</p>
  <details><summary>Como obter as credenciais?</summary><ol><li>Acesse o <a href="https://direct.uber.com/" target="_blank" rel="noopener noreferrer">painel Uber Direct</a> e configure a conta.</li><li>Na aba Developer, selecione o ambiente correto e copie Customer ID, Client ID e Client Secret.</li><li>Obtenha a chave de assinatura dos webhooks no painel; não utilize o Client Secret no lugar dela.</li></ol></details>
  <p>Conta: {status?.account_verified?'Acesso verificado':refreshing?'Consultando…':'Acesso não confirmado'} · Ambiente: {environment==='production'?'Produção':'Teste'}</p>
  {status?.configured&&<section aria-label="Validação Uber Direct">
   <h4>Notificações de entrega</h4>
   <p>Ambiente: {webhook?.events_verified?'Teste confirmado por evento assinado':'Pendente de confirmação'} · Contratação: Não liberada</p>
   {environment==='production'?<p>O receptor de produção depende da liberação técnica.</p>:<>
    <p>Eventos autênticos: {webhook?.events_verified?'Recebimento verificado':'Aguardando confirmação'}</p>
    {webhook?.can_enable&&!webhook.receiver_enabled&&<><label><input type="checkbox" checked={consent} disabled={busy||refreshing} onChange={e=>setConsent(e.target.checked)}/> Autorizo receber notificações da minha conta de teste.</label><button type="button" disabled={!consent||busy||refreshing} onClick={()=>void enableWebhook()}>Preparar endereço de teste</button></>}
    {webhook?.receiver_enabled&&typeof webhook.callback_url==='string'&&/^https:\/\/pitacco\.com\.br\/api\/integrations\/webhooks\/uber-direct\/sandbox\/[0-9a-f-]{36}$/.test(webhook.callback_url)&&<>
     <label>Endereço exclusivo do webhook<input readOnly value={webhook.callback_url} onFocus={e=>e.currentTarget.select()}/></label>
     <button type="button" className="secondary" onClick={async()=>{try{await navigator.clipboard.writeText(webhook.callback_url);if(live.current)setMessage('Endereço copiado.')}catch{if(live.current)setMessage('Selecione o endereço acima para copiar.')}}}>Copiar endereço</button>
     <p>No painel Uber Direct, abra Developer → Webhooks, crie um webhook do tipo Delivery Status e cole este endereço. Use somente a conta de teste. A entrega real permanece indisponível.</p>
    </>}
   </>}
  </section>}
  {status?.setup_available&&!status.configured&&<form ref={form} autoComplete="off" onSubmit={save}>
   <label>Customer ID<input required name="customer_id" maxLength={36} disabled={busy} autoComplete="off"/></label>
   <label>Client ID<input required name="client_id" maxLength={512} disabled={busy} autoComplete="off"/></label>
   <label>Client Secret<input required name="client_secret" type="password" autoComplete="new-password" maxLength={2048} disabled={busy}/></label>
   <label>Chave de assinatura do webhook<input required name="webhook_signing_key" type="password" autoComplete="new-password" maxLength={2048} disabled={busy}/></label>
   <label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={busy}/> Autorizo a consulta de acesso à minha conta e o armazenamento protegido das credenciais. Nenhuma corrida será contratada.</label>
   <button type="submit" disabled={!confirmed||busy||refreshing}>{busy?'Validando…':'Testar e salvar'}</button>
  </form>}
  {!status?.setup_available&&!status?.configured&&<p>A configuração depende da liberação técnica pelo Control Center.</p>}
  <button type="button" className="secondary" disabled={busy||refreshing} onClick={()=>void refresh()}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
