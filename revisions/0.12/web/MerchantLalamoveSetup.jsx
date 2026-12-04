import React,{useEffect,useRef,useState} from 'react';
export default function MerchantLalamoveSetup(props){
 const [environment,setEnvironment]=useState('production');
 const [busy,setBusy]=useState(false);
 return <section aria-label="Ambiente Lalamove"><label>Ambiente<select value={environment} disabled={busy} onChange={e=>setEnvironment(e.target.value)}><option value="production">Produção</option><option value="sandbox">Teste</option></select></label><LalamoveEnvironmentSetup key={props.storeId+':'+environment} {...props} environment={environment} onBusy={setBusy}/></section>;
}
function LalamoveEnvironmentSetup({client,storeId,onChanged,environment,onBusy}){
 const [status,setStatus]=useState(null),[message,setMessage]=useState(''),[busy,setBusy]=useState(false),[confirmed,setConfirmed]=useState(false);
 const form=useRef(null),live=useRef(false),running=useRef(false);
 async function refresh(){
  try{const r=await client.rpc('pitacco_lalamove_merchant_setup_status',{p_store:storeId,p_environment:environment});
   if(!live.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data.revision)){setStatus(null);setMessage('Configuração indisponível neste ambiente.');return}
   setStatus(r.data);
  }catch{if(live.current){setStatus(null);setMessage('Não foi possível consultar a conexão.');}}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false;form.current?.reset()}},[client,storeId,environment]);
 async function save(e){
  e.preventDefault();if(running.current||!confirmed||!status?.setup_available||status.configured)return;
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
 return <section className="mih-detail" aria-label="Configuração Lalamove">
  <h4>Conecte sua própria conta Lalamove</h4><p>Os custos das entregas pertencem à sua conta. O Pitacco não utiliza uma carteira compartilhada.</p>
  <details><summary>Como obter as credenciais?</summary><ol><li>Crie sua conta corporativa Lalamove.</li><li>Acesse o <a href="https://partnerportal.lalamove.com/login" target="_blank" rel="noopener noreferrer">Portal de Parceiros</a>.</li><li>Confira o saldo e obtenha as chaves do ambiente escolhido.</li><li>Informe as chaves neste formulário protegido.</li></ol></details>
  <p>{status?.configured?'Credenciais cadastradas':'Conexão não confirmada'} · {environment==='production'?'Produção':'Teste'}</p>
  <p><strong>Modais na cotação:</strong> bicicleta e moto até 3 km; somente moto acima de 3 km até 7 km, conforme a disponibilidade do parceiro. Não é necessário definir um veículo fixo.</p>
  {status?.configured&&<p>Webhook: {status.webhook_verified?'Verificado':'Pendente'} · Contratação: {status.dispatch_enabled?'Disponível':'Não liberada'}</p>}
  {status?.setup_available&&!status.configured&&<form ref={form} autoComplete="off" onSubmit={save}>
   <label>API Key<input required name="api_key" autoComplete="off" maxLength={2048} disabled={busy} placeholder={environment==='production'?'pk_prod_…':'pk_test_…'}/></label>
   <label>API Secret<input required name="api_secret" type="password" autoComplete="new-password" maxLength={2048} disabled={busy} placeholder={environment==='production'?'sk_prod_…':'sk_test_…'}/></label>
   <label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={busy}/> Autorizo a verificação e o armazenamento das credenciais desta conta.</label>
   <button type="submit" disabled={!confirmed||busy}>{busy?'Validando…':'Testar e salvar'}</button>
  </form>}
  {!status?.setup_available&&<p>A configuração depende da liberação técnica pelo Control Center.</p>}
  <button type="button" className="secondary" onClick={()=>void refresh()} disabled={busy}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
