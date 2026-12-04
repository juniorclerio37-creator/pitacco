import React,{useEffect,useRef,useState} from 'react';
const labels={DriverAccepted:'Entregador aceitou',DriverArrived:'Entregador chegou',DriverBeginCharge:'Início da entrega',DriverCanceled:'Entregador cancelou',BroadcastTimeout:'Busca expirada',OrderCompleted:'Entrega finalizada',OrderClosed:'Pedido encerrado'};
const states={pending_reconciliation:'Aguardando reconciliação',reconciled:'Reconciliado',attention:'Requer atenção'};
function valid(data){
 return data&&['verified_accounts','received_24h','pending'].every(k=>Number.isSafeInteger(data[k])&&data[k]>=0)&&Array.isArray(data.recent)&&data.recent.length<=20&&data.recent.every(e=>Object.hasOwn(labels,e.type)&&Object.hasOwn(states,e.state)&&Number.isFinite(Date.parse(e.received_at)));
}
export default function Control99EntregaInbox({client,storeId=null}){
 const [binding,setBinding]=useState(null);
 const [data,setData]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(false);
 const mounted=useRef(false),running=useRef(false),version=useRef(0);
 async function refresh(){
  if(running.current)return;
  running.current=true;const ticket=++version.current;setBusy(true);
  try{
   const r=storeId?await client.rpc('pitacco_owner_99entrega_store_webhook_status',{p_store:storeId}):await client.rpc('pitacco_99entrega_inbox_diagnostics');
   if(!mounted.current||ticket!==version.current)return;
   if(storeId){
    if(r.error||r.data?.store_id!==storeId||typeof r.data.account_bound!=='boolean'||!Number.isSafeInteger(r.data.received_24h)||r.data.received_24h<0){setBinding(null);setError(true);return}
    setBinding(r.data);setError(false);return;
   }
   if(r.error||!valid(r.data)){setData(null);setError(true);return}
   setData({verified_accounts:r.data.verified_accounts,received_24h:r.data.received_24h,pending:r.data.pending,recent:r.data.recent.map(({type,state,received_at})=>({type,state,received_at}))});setError(false);
  }catch{if(mounted.current&&ticket===version.current){setData(null);setError(true)}}
  finally{if(ticket===version.current){running.current=false;if(mounted.current)setBusy(false)}}
 }
 useEffect(()=>{mounted.current=true;running.current=false;void refresh();return()=>{mounted.current=false;version.current++;running.current=false}},[client,storeId]);
 return <section className="ih-webhook" aria-label="Monitor de eventos da 99Entrega">
  <h4>Monitor de eventos · 99Entrega</h4>
  <p>Homologação. Registros autenticados aguardam reconciliação; recebimento não significa alteração de um pedido.</p>
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>{busy?'Consultando…':'Atualizar eventos'}</button>
  {error&&<p role="status">Diagnóstico indisponível. Verifique a implantação e a autenticação em dois fatores.</p>}
  {storeId&&binding&&<><p>{binding.account_bound?'Conta vinculada à credencial vigente; configuração do receptor e confirmação do parceiro ainda necessárias.':'Conta de webhook ainda não vinculada à credencial vigente.'}</p>{binding.account_bound&&<p>Identificador do receptor: <code>{binding.receiver_id}</code></p>}<p>Eventos recebidos nas últimas 24 h: {binding.received_24h}</p></>}
  {!storeId&&!data&&!error&&<p role="status">Consultando registros…</p>}
  {data&&<><div className="ih-metrics">
   <article><div><small>Contas verificadas</small><strong>{data.verified_accounts}</strong></div></article>
   <article><div><small>Eventos nas últimas 24 h</small><strong>{data.received_24h}</strong></div></article>
   <article><div><small>Pendentes</small><strong>{data.pending}</strong></div></article>
  </div>
  {data.verified_accounts===0&&<p>Nenhuma conta de webhook verificada neste ambiente.</p>}
  {data.recent.length===0?<p>Nenhum evento registrado.</p>:<ul>{data.recent.map((e,i)=><li key={i}><strong>{labels[e.type]}</strong> · {states[e.state]} · {new Date(e.received_at).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}</li>)}</ul>}
  </>}
 </section>
}
