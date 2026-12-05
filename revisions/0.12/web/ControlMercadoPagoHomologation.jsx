import React,{useEffect,useRef,useState} from 'react';
import {CheckCircle2,Circle,RefreshCw} from 'lucide-react';
import {mpHomologationEvidence} from './mercadoPagoHomologation.mjs';
export default function ControlMercadoPagoHomologation({client,storeId}){
 const [data,setData]=useState({}),[busy,setBusy]=useState(false),[error,setError]=useState(false),[refresh,setRefresh]=useState(0);
 const seq=useRef(0);
 useEffect(()=>{
  const generation=++seq.current;setData({});setBusy(true);setError(false);
  const rpc=async(name,args)=>{try{const r=await client.rpc(name,args);return r.error?null:r.data}catch{return null}};
  Promise.all([rpc('pitacco_mercado_pago_vault_status',{p_environment:'sandbox'}),rpc('pitacco_mp_webhook_sandbox_diagnostics'),storeId?rpc('pitacco_mp_store_oauth_status',{p_store:storeId}):Promise.resolve(null)]).then(([vault,webhook,oauth])=>{
   if(seq.current!==generation)return;
   setData({vault,webhook,oauth});setError(!vault||!webhook||!!storeId&&!oauth);setBusy(false);
  });
  return()=>{seq.current++};
 },[client,storeId,refresh]);
 const rows=mpHomologationEvidence(data),count=rows.filter(r=>r.state==='verified').length;
 const labels={verified:'Evidência registrada',pending:'Pendente',unknown:'Não verificado','not-implemented':'Teste ainda não disponível'};
 return <section className="ih-webhook" aria-label="Homologação Mercado Pago">
  <h3>Homologação Mercado Pago · Sandbox</h3>
  <p>Consulte as evidências registradas no servidor. Nenhum pagamento ou estorno será realizado nesta tela.</p>
  <strong>{count} de {rows.length} etapas com evidência</strong>
  <progress value={count} max={rows.length} aria-label="Progresso de validação interna" style={{width:'100%'}}/>
  <ul style={{listStyle:'none',padding:0}}>{rows.map(r=><li key={r.id} style={{display:'flex',alignItems:'flex-start',gap:10,padding:'10px 0',borderBottom:'1px solid rgba(128,128,128,.25)'}}>
   {r.state==='verified'?<CheckCircle2 size={19}/>:<Circle size={19}/>}<div><strong>{r.title}</strong><br/><small>{labels[r.state]}{r.revision?' · revisão '+r.revision:''}{r.at?' · '+new Date(r.at).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'}):''}</small></div>
  </li>)}</ul>
  {!storeId&&<p>Selecione a loja de teste para consultar o OAuth.</p>}
  {error&&<p role="status">Parte da consulta não foi confirmada. Confira a instalação, a autenticação multifator e o vínculo de gestor da loja de teste.</p>}
  <button type="button" disabled={busy} onClick={()=>setRefresh(n=>n+1)}><RefreshCw size={16}/>{busy?'Consultando…':'Consultar evidências de homologação'}</button>
  <p>Credenciais e webhook são evidências históricas, não um novo teste de autenticação nem confirmação de pagamento. A avaliação oficial de produção é separada. Split permanece desativado.</p>
 </section>;
}
