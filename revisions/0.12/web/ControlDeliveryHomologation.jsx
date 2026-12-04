import React,{useEffect,useRef,useState} from 'react';
import {runDeliveryPreflight,preflightProviders} from './deliveryHomologationPreflight.mjs';
const labels={credentials:'Credenciais',authentication:'Autenticação',environment:'Ambiente de teste',webhook:'Eventos / webhook',quote:'Cotação',dispatch:'Solicitação',tracking:'Acompanhamento',cancel:'Cancelamento e conciliação',approval:'Aprovação comercial'};
const statuses={passed:'Confirmado nesta execução',pending:'Pendente',unavailable:'Não confirmado',observed:'Monitor consultado',manual:'Ferramenta existente',recorded:'Registrado no servidor'};
export default function ControlDeliveryHomologation({client,provider,onOpenIfood}){
 const [report,setReport]=useState(null),[busy,setBusy]=useState(false),[failed,setFailed]=useState(false);
 const generation=useRef(0),running=useRef(false);
 useEffect(()=>{generation.current++;running.current=false;setReport(null);setBusy(false);setFailed(false);return()=>{generation.current++;running.current=false}},[client,provider]);
 if(!preflightProviders.includes(provider))return null;
 async function run(){
  if(running.current)return;
  const ticket=++generation.current;running.current=true;setBusy(true);setFailed(false);setReport(null);
  try{
   const result=await runDeliveryPreflight(provider,{rpc:(...args)=>client.rpc(...args),invoke:(...args)=>client.functions.invoke(...args)});
   if(ticket===generation.current)setReport({...result,checkedAt:new Date().toISOString()});
  }catch{if(ticket===generation.current)setFailed(true)}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 return <section className="ih-webhook" aria-label="Verificação de homologação logística"><h4>Verificação de homologação</h4><p>Confere o cofre e as APIs de diagnóstico existentes. Esta etapa não cria entregas, não autoriza custos e não substitui os cenários oficiais de homologação.</p>
 <div className="ih-detail-actions"><button type="button" disabled={busy} onClick={()=>void run()}>{busy?'Verificando…':'Executar verificação automática'}</button>{provider==='ifood-shipping'&&<button type="button" className="secondary" onClick={onOpenIfood}>Abrir homologação Shipping</button>}</div>
 {failed&&<p role="alert">Não foi possível concluir a verificação.</p>}
 {report&&<div role="status"><p>Consulta em {new Date(report.checkedAt).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}. Resultado desta sessão, não certificado de homologação.</p><ol>{report.steps.map(s=><li key={s.key}><strong>{labels[s.key]} · {statuses[s.status]}</strong><p>{s.detail}</p></li>)}</ol>{<div><h5>Evidências anteriores · ambiente de teste</h5><p>Registros do mesmo cenário, consultados diretamente no histórico de entregas. Não correspondem necessariamente à credencial global testada acima.</p>{report.scenarios===null?<p>Histórico indisponível.</p>:report.scenarios.length===0?<p>Nenhum cenário de teste registrado.</p>:<ul>{report.scenarios.map(s=><li key={s.scenario_id}><strong>{s.quoted_at?'Cotação: '+new Date(s.quoted_at).toLocaleString('pt-BR'):'Validade da cotação: '+new Date(s.expires_at).toLocaleString('pt-BR')}{s.credential_revision!==null?' · revisão '+s.credential_revision:''}</strong><p>{s.current_credential===null?'Revisão da credencial não registrada':s.current_credential?'Credencial do cenário vigente':'Credencial histórica ou indisponível'} · Cotação registrada · Solicitação: {s.dispatch_recorded?'registrada':'sem evidência'} · Rastreamento: {s.tracking_recorded?'registrado':'sem evidência'} · Cancelamento e revisão: {s.cancellation_recorded?'registrados':s.cancellation_observed?'cancelamento observado; conciliação pendente':'sem evidência'}</p></li>)}</ul>}</div>}<p>Disponibilidade comercial: {report.releaseAvailable===true?'liberada no registro':report.releaseAvailable===false?'não liberada':'não confirmada'}. Homologação completa não demonstrada por esta verificação.</p></div>}
 </section>;
}
