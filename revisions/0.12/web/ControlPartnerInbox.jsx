import React,{useEffect,useState} from 'react';
const states={pending_reconciliation:'Aguardando reconciliação',reconciled:'Reconciliado',attention:'Requer atenção'};
const labels={pending:'Buscando entregador',pickup:'Entregador a caminho',pickup_complete:'Coletado',dropoff:'Em entrega',delivered:'Entregue',canceled:'Cancelamento',returned:'Retorno',ASSIGNING_DRIVER:'Buscando entregador',ON_GOING:'Entregador aceitou',PICKED_UP:'Coletado',COMPLETED:'Entregue',CANCELED:'Cancelamento',REJECTED:'Busca encerrada',EXPIRED:'Busca expirada'};
function valid(d){return d&&['verified_accounts','received_24h','pending'].every(k=>Number.isSafeInteger(d[k])&&d[k]>=0)&&Array.isArray(d.recent)&&d.recent.length<=20&&d.recent.every(e=>Object.hasOwn(states,e.state)&&(e.provider_status===null||Object.hasOwn(labels,e.provider_status))&&Number.isFinite(Date.parse(e.received_at)))}
export default function ControlPartnerInbox({client,provider}){
 const [data,setData]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(false),[refresh,setRefresh]=useState(0);
 useEffect(()=>{let alive=true;setBusy(true);setError(false);setData(null);
  Promise.resolve().then(()=>client.rpc('pitacco_partner_inbox_diagnostics',{p_provider:provider})).then(r=>{if(!alive)return;if(r.error||!valid(r.data)){setError(true);return}setData(r.data)}).catch(()=>{if(alive)setError(true)}).finally(()=>{if(alive)setBusy(false)});
  return()=>{alive=false};
 },[client,provider,refresh]);
 return <section className="ih-webhook" aria-label="Monitor de eventos"><h4>Monitor de eventos · {provider==='uber-direct'?'Uber Direct':'Lalamove'}</h4><p>Homologação: eventos autenticados e armazenados, ainda sujeitos a consulta oficial da entrega.</p>
 <button type="button" className="secondary" disabled={busy} onClick={()=>setRefresh(n=>n+1)}>{busy?'Consultando…':'Atualizar eventos'}</button>
 {error&&<p role="status">Diagnóstico indisponível. Verifique a implantação e o segundo fator.</p>}
 {data&&<><div className="ih-metrics"><article><div><small>Contas verificadas</small><strong>{data.verified_accounts}</strong></div></article><article><div><small>Eventos em 24 h</small><strong>{data.received_24h}</strong></div></article><article><div><small>Pendentes</small><strong>{data.pending}</strong></div></article></div>
 {data.recent.length?<ul>{data.recent.map((e,i)=><li key={i}><strong>{labels[e.provider_status]||'Atualização da entrega'}</strong> · {states[e.state]} · {new Date(e.received_at).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}</li>)}</ul>:<p>Nenhum evento registrado neste ambiente.</p>}</>}
 </section>
}
