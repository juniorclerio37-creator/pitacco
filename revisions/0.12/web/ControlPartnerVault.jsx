import React,{useEffect,useRef,useState} from 'react';
const fieldsByProvider={'ifood-shipping':[['client_id','Client ID de teste',false],['client_secret','Client Secret de teste',true]],'uber-direct':[['customer_id','Customer ID',false],['client_id','Client ID',false],['client_secret','Client Secret',true]],lalamove:[['api_key','API Key de teste',false],['api_secret','API Secret de teste',true]]};
export default function ControlPartnerVault({client,provider,onChanged}){
 const fields=fieldsByProvider[provider], [status,setStatus]=useState(null),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[confirmed,setConfirmed]=useState(false),[test,setTest]=useState(null);
 const alive=useRef(false),running=useRef(false),form=useRef(null);
 async function refresh(){
  try{const r=await client.rpc('pitacco_partner_vault_status',{p_provider:provider});
   if(!alive.current)return;
   if(r.error||typeof r.data?.configured!=='boolean'||!Number.isSafeInteger(r.data?.revision)){setStatus(null);setNotice('Cofre indisponível. Confira a autenticação multifator.');return;}
   setStatus(r.data);
  }catch{if(alive.current){setStatus(null);setNotice('Não foi possível consultar o cofre.');}}
 }
 useEffect(()=>{alive.current=true;void refresh();return()=>{alive.current=false;form.current?.reset()}},[client,provider]);
 async function run(e){
  e?.preventDefault();const save=!!e;if(running.current||!status||(save&&!confirmed)||(!save&&!status.configured))return;
  const credentials=save?Object.fromEntries(fields.map(([key])=>[key,String(new FormData(e.currentTarget).get(key)||'')])):null;
  if(save){e.currentTarget.reset();setConfirmed(false);}
  const body={action:save?'save_partner_sandbox':'retest_partner_sandbox',provider,expected_revision:status.revision,...(save?{fields:credentials}:{})};
  running.current=true;setBusy(true);setTest(null);setNotice('');
  try{
   const r=await client.functions.invoke('integration-vault-pilot',{body});
   if(!alive.current)return;
   if(r.error||r.data?.authenticated!==true||r.data.provider!==provider||r.data.revision!==status.revision+(save?1:0))throw Error('unconfirmed');
   setTest(r.data);setNotice(save?'Autenticação confirmada e credenciais gravadas. Homologação pendente.':'Autenticação confirmada no último teste. Homologação pendente.');await refresh();onChanged?.();
  }catch{if(alive.current){setNotice('Não foi possível confirmar o resultado. Atualize a situação.');await refresh()}}
  finally{if(credentials)for(const key of Object.keys(credentials))credentials[key]='';running.current=false;if(alive.current)setBusy(false)}
 }
 if(!fields)return null;
 return <section className="ih-webhook" aria-label="Credenciais de homologação"><h4>{provider==='ifood-shipping'?'Cofre de homologação Shipping':'Conexão de homologação'}</h4>
  {provider==='ifood-shipping'&&<p>Cadastro protegido e separado, ainda não utilizado pelo polling nem pelo webhook. Compare o Client ID com o aplicativo Teste (C) no Developer Portal. Não cadastre credenciais comerciais.</p>}
  <p>O teste verifica autenticação sem criar entregas. A aprovação comercial e os vínculos de lojas são etapas independentes.</p>
  <p>{status?status.configured?'Credencial protegida · revisão '+status.revision:'Nenhuma credencial armazenada.':'Disponibilidade não confirmada.'}</p>
  {status?.tested_at&&<p>Último cadastro validado: {new Date(status.tested_at).toLocaleString('pt-BR')}</p>}
  {test?.client_id&&provider==='ifood-shipping'&&<p>Client ID autenticado: <code>{test.client_id}</code></p>}
  {test&&<p>Ambiente: {test.environment_verified?'Sandbox confirmado':'Ainda não confirmado'}{Number.isSafeInteger(test.city_count)?' · '+test.city_count+' cidades retornadas':''}.</p>}
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar cofre</button>{status?.configured&&<button type="button" className="secondary" disabled={busy} onClick={()=>void run()}>Testar credencial armazenada</button>}
  {status&&<form ref={form} onSubmit={run} autoComplete="off">{fields.map(([key,label,secret])=><label key={key}>{label}<input name={key} type={secret?'password':'text'} required maxLength={secret?2048:512} disabled={busy} autoComplete={secret?'new-password':'off'}/></label>)}
   <label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={busy}/> Confirmo que estas credenciais são destinadas a testes.</label>
   <button type="submit" disabled={!confirmed||busy}>{busy?'Validando…':'Testar e salvar no cofre'}</button>
  </form>}{notice&&<p role="status">{notice}</p>}
 </section>
}
