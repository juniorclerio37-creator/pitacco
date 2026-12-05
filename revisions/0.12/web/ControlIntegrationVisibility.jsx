import React,{useEffect,useRef,useState} from 'react';
export default function ControlIntegrationVisibility({client,provider,onChanged}){
 const [row,setRow]=useState(null),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[refresh,setRefresh]=useState(0);
 const epoch=useRef(0),running=useRef(false);
 const valid=data=>data?.provider===provider&&typeof data.visible==='boolean'&&Number.isSafeInteger(data.revision);
 useEffect(()=>{
  const n=++epoch.current;setRow(null);setNotice('');
  client.rpc('pitacco_owner_integration_visibility',{p_provider:provider}).then(r=>{if(n!==epoch.current)return;if(r.error||!valid(r.data)){setNotice('Disponibilidade não confirmada. Confira o segundo fator e a instalação do servidor.');return}setRow(r.data)}).catch(()=>{if(n===epoch.current)setNotice('Não foi possível consultar a disponibilidade.')});
  return()=>{epoch.current++};
 },[client,provider,refresh]);
 async function save(){
  if(running.current||!row)return;
  const visible=!row.visible,n=epoch.current;
  if(!window.confirm(visible?'Liberar a configuração deste parceiro no painel dos lojistas? Operações reais continuam sujeitas à homologação.':'Ocultar a configuração pendente deste parceiro? Conexões comerciais já liberadas não serão alteradas.'))return;
  running.current=true;setBusy(true);setNotice('');
  try{
   const r=await client.rpc('pitacco_owner_set_integration_visibility',{p_provider:provider,p_visible:visible,p_revision:row.revision});
   if(n!==epoch.current)return;
   if(r.error||!valid(r.data)||r.data.visible!==visible)throw Error('unconfirmed');
   setRow(r.data);setNotice(visible?'Configuração liberada no painel do lojista.':'Configuração pendente ocultada.');onChanged?.();
  }catch{if(n===epoch.current){setRow(null);setNotice('Alteração não confirmada. Atualize antes de repetir.')}}
  finally{running.current=false;if(n===epoch.current)setBusy(false)}
 }
 return <section className="ih-webhook" aria-label="Visibilidade no painel do lojista">
  <h3>Exibição no painel do lojista</h3><p>Libere o card e os recursos de configuração já autorizados, independentemente da homologação comercial.</p>
  <p><strong>{row?row.visible?'Visível para configuração':'Oculto até liberação':'Situação não confirmada'}</strong></p>
  <button type="button" disabled={!row||busy} onClick={()=>void save()}>{busy?'Salvando…':row?.visible?'Ocultar configuração':'Liberar no painel do lojista'}</button>
  <button type="button" className="secondary" disabled={busy} onClick={()=>setRefresh(n=>n+1)}>Atualizar situação</button>
  <p>Não aprova pagamentos, despachos, credenciais nem operações reais. Conexões comerciais existentes continuam sob sua liberação própria.</p>
  {notice&&<p role="status">{notice}</p>}
 </section>
}
