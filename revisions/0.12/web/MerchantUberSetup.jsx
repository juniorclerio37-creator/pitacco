import React,{useEffect,useRef,useState} from 'react';
export default function MerchantUberSetup(props){
 const [environment,setEnvironment]=useState('production'),[busy,setBusy]=useState(false);
 return <section aria-label="Ambiente Uber Direct"><label>Ambiente<select value={environment} disabled={busy} onChange={e=>setEnvironment(e.target.value)}><option value="production">Produção</option><option value="sandbox">Teste</option></select></label><UberEnvironment key={props.storeId+':'+environment} {...props} environment={environment} onBusy={setBusy}/></section>;
}
function UberEnvironment({client,storeId,environment,onChanged,onBusy}){
 const [status,setStatus]=useState(null),[message,setMessage]=useState(''),[busy,setBusy]=useState(false),[refreshing,setRefreshing]=useState(false),[confirmed,setConfirmed]=useState(false);
 const live=useRef(false),generation=useRef(0),running=useRef(false),form=useRef(null);
 async function refresh(){
  const seq=++generation.current;setRefreshing(true);setStatus(null);
  try{
   const r=await client.rpc('pitacco_uber_merchant_status',{p_store:storeId,p_environment:environment});
   if(!live.current||seq!==generation.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data.revision)||typeof r.data.setup_available!=='boolean')throw Error('unconfirmed');
   setStatus(r.data);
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
 return <section className="mih-detail" aria-label="Configuração Uber Direct">
  <h4>Conecte sua própria conta Uber Direct</h4><p>As entregas serão cobradas na conta da sua loja, sem carteira compartilhada do Pitacco.</p>
  <details><summary>Como obter as credenciais?</summary><ol><li>Acesse o <a href="https://direct.uber.com/" target="_blank" rel="noopener noreferrer">painel Uber Direct</a> e configure a conta.</li><li>Na aba Developer, selecione o ambiente correto e copie Customer ID, Client ID e Client Secret.</li><li>Obtenha a chave de assinatura dos webhooks no painel; não utilize o Client Secret no lugar dela.</li></ol></details>
  <p>Conta: {status?.account_verified?'Acesso verificado':refreshing?'Consultando…':'Acesso não confirmado'} · Ambiente: {environment==='production'?'Produção':'Teste'}</p>
  {status?.configured&&<section aria-label="Validação Uber Direct"><p>Ambiente: {status.environment_verified?'Verificado':'Pendente de confirmação'} · Webhook: {status.webhook_verified?'Verificado':'Pendente'} · Contratação: {status.dispatch_enabled?'Disponível':'Não liberada'}</p></section>}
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
