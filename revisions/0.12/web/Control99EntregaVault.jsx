import React,{useEffect,useRef,useState} from 'react';
export default function Control99EntregaVault({client,onChanged,storeId=null}){
 const [status,setStatus]=useState(null),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[confirmed,setConfirmed]=useState(false);
 const [lastTest,setLastTest]=useState(null);
 const mounted=useRef(false),form=useRef(null),running=useRef(false);
 async function refresh(){
  try{const r=await (storeId?client.rpc('pitacco_99entrega_store_vault_status',{p_store:storeId}):client.rpc('pitacco_99entrega_vault_status'));
   if(!mounted.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data?.revision)||(storeId&&r.data.store_id!==storeId)){setStatus(null);setNotice('Cofre indisponível ou segundo fator necessário.');return}
   setStatus(r.data);
  }catch{if(mounted.current){setStatus(null);setNotice('Não foi possível consultar o cofre.')}}
 }
 useEffect(()=>{mounted.current=true;void refresh();return()=>{mounted.current=false;form.current?.reset()}},[client,storeId]);
 async function submit(e){
  e.preventDefault();if(running.current||!status||!confirmed)return;
  const fields=new FormData(e.currentTarget);
  const body={action:storeId?'save_99entrega_store_sandbox':'save_99entrega_sandbox',...(storeId?{store_id:storeId}:{}),expected_revision:status.revision,client_id:String(fields.get('client_id')||''),client_secret:String(fields.get('client_secret')||'')};
  e.currentTarget.reset();setConfirmed(false);setLastTest(null);setBusy(true);running.current=true;setNotice('');
  try{
   const r=await client.functions.invoke('integration-vault-pilot',{body});
   if(!mounted.current)return;
   if(r.error||r.data?.configured!==true||r.data?.authenticated!==true||(storeId&&r.data.store_id!==storeId)){setNotice('Não foi possível confirmar o teste e a gravação. Atualize a situação antes de tentar novamente.');await refresh();return}
   setNotice('Autenticação OAuth aceita e credenciais gravadas. O ambiente da conta e a homologação ainda precisam ser confirmados.');await refresh();onChanged?.();
  }catch{if(mounted.current){setNotice('Resultado não confirmado. Atualize a situação.');await refresh()}}
  finally{body.client_id='';body.client_secret='';running.current=false;if(mounted.current)setBusy(false)}
 }
 async function retest(){
  if(running.current||!status?.configured)return;
  running.current=true;setBusy(true);setNotice('');setLastTest(null);
  try{
   const r=await client.functions.invoke('integration-vault-pilot',{body:{action:storeId?'retest_99entrega_store_sandbox':'retest_99entrega_sandbox',...(storeId?{store_id:storeId}:{}),expected_revision:status.revision}});
   if(!mounted.current)return;
   if(r.error||r.data?.authenticated!==true||r.data?.revision!==status.revision||(storeId&&r.data.store_id!==storeId)){setNotice('Não foi possível confirmar a autenticação. Confira a situação do cofre.');await refresh();return}
   setLastTest({revision:r.data.revision,expires_at:r.data.expires_at});
   setNotice('Autenticação confirmada com a credencial armazenada. Homologação ainda pendente.');
  }catch{if(mounted.current)setNotice('Teste indisponível. Tente novamente.')}
  finally{running.current=false;if(mounted.current)setBusy(false)}
 }
 return <section className="ih-webhook" aria-label={storeId?'Credenciais da loja · 99Entrega':'Credenciais globais da 99Entrega'}>
  <h4>{storeId?'Credenciais da loja · 99Entrega':'Cofre de credenciais · 99Entrega'}</h4>
  <p>{storeId?'Credencial exclusiva desta loja, separada da conta global. Autenticação não habilita entregas; vínculo da conta e homologação ainda pendentes.':'Cadastro global destinado à homologação. Nenhum pedido ou entrega será solicitado. O OAuth não comprova sozinho o ambiente da conta.'}</p>
  <p>{status?status.configured?'Credenciais armazenadas · revisão '+status.revision:'Nenhuma credencial cadastrada neste cofre.':'Disponibilidade não confirmada.'}</p>
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação do cofre</button>
  {status?.configured&&<button type="button" className="secondary" disabled={busy} onClick={()=>void retest()}>Testar credencial armazenada</button>}
  {lastTest&&status?.revision===lastTest.revision&&<p role="status">Validade do token obtido no último teste: {new Date(lastTest.expires_at).toLocaleString('pt-BR')}. Não é confirmação de conexão permanente.</p>}
  {status&&<form ref={form} onSubmit={submit} autoComplete="off">
   <label>Client ID<input required name="client_id" maxLength={512} autoComplete="off" disabled={busy}/></label>
   <label>Client Secret<input required type="password" name="client_secret" maxLength={2048} autoComplete="new-password" disabled={busy}/></label>
   <label><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/> Confirmo que são credenciais destinadas à homologação da 99Entrega.</label>
   <button type="submit" disabled={busy||!confirmed}>{busy?'Validando…':'Testar e salvar no cofre'}</button>
  </form>}
  {notice&&<p role="status">{notice}</p>}
 </section>
}
