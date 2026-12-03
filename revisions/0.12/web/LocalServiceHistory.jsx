import React,{useEffect,useState} from 'react';
const money=n=>Number(n||0).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const date=v=>v?new Date(v).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'}):'';
const today=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Sao_Paulo',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
const labels={dinheiro:'Dinheiro',cartao_credito:'Crédito',cartao_debito:'Débito',pix_manual:'Pix manual',pix_maquininha:'Pix na maquininha',voucher_alelo:'Alelo',voucher_pluxee:'Pluxee / Sodexo',voucher_vr:'VR',voucher_ticket:'Ticket'};
function LocalServiceRefund({client,storeId,tabId,settlement}){
 const [status,setStatus]=useState(null),[error,setError]=useState(''),[reason,setReason]=useState(''),[reference,setReference]=useState(''),[confirmed,setConfirmed]=useState(false),[busy,setBusy]=useState(false),[request,setRequest]=useState(null);
 useEffect(()=>{let live=true;client.rpc('pitacco_local_service_refund_status',{p_store:storeId,p_tab:tabId}).then(({data,error})=>{if(!live)return;if(error||!['refunded','not_refunded'].includes(data?.status)){setError(error?.message||'Não foi possível consultar o estorno.');return}setStatus(data)}).catch(()=>{if(live)setError('Não foi possível consultar o estorno.')});return()=>{live=false}},[client,storeId,tabId]);
 async function record(e){
  e.preventDefault();if(busy||!confirmed||reason.trim().length<3||!reference.trim()||status?.status!=='not_refunded')return;
  if(!request&&!globalThis.crypto?.randomUUID){setError('Identificador seguro indisponível. Atualize o aplicativo.');return}
  const id=request||globalThis.crypto.randomUUID();setRequest(id);setBusy(true);setError('');
  try{
   const {data,error}=await client.rpc('pitacco_local_service_record_refund',{p_store:storeId,p_tab:tabId,p_request:id,p_expected_cents:Math.round(Number(settlement.amount)*100),p_reason:reason.trim(),p_reference:reference.trim(),p_confirmed:true});
   if(error)throw error;if(data?.status!=='refunded'||data?.tab_id!==tabId)throw new Error('Não foi possível confirmar o registro.');
   setStatus(data);
  }catch(e){setError(e?.message||'Não foi possível confirmar o registro. Consulte o histórico antes de devolver novamente.')}finally{setBusy(false)}
 }
 return <section className="panel" aria-label="Estorno da comanda"><h4>Estorno integral</h4>
 {error&&<p role="alert">{error}</p>}
 {status?.status==='refunded'?<><strong>Estorno registrado: {money(status.amount)}</strong><p>{date(status.confirmed_at)} · {status.reason}</p><p>Referência: {status.external_reference}</p></>:status?.status==='not_refunded'?<form onSubmit={record}>
 <p>Valor integral: <strong>{money(settlement.amount)}</strong>. O Pitacco apenas registra uma devolução já realizada no dinheiro, Pix ou terminal original. Não devolve dinheiro automaticamente.</p>
 <label>Motivo<input required minLength={3} maxLength={500} disabled={busy||!!request} value={reason} onChange={e=>setReason(e.target.value)}/></label>
 <label>Referência do comprovante ou registro do caixa<input required maxLength={160} disabled={busy||!!request} value={reference} onChange={e=>setReference(e.target.value)}/></label>
 <label><input type="checkbox" checked={confirmed} disabled={busy||!!request} onChange={e=>setConfirmed(e.target.checked)}/> Confirmo que já devolvi integralmente este valor ao cliente.</label>
 <button type="submit" disabled={busy||!confirmed||reason.trim().length<3||!reference.trim()}>{busy?'Registrando…':request?'Tentar confirmar novamente':'Registrar estorno realizado'}</button>
 </form>:!error&&<p>Consultando registro de estorno…</p>}
 </section>
}
export default function LocalServiceHistory({client,storeId,onBack}){
 const [start,setStart]=useState(today),[end,setEnd]=useState(today),[query,setQuery]=useState(()=>({start:today(),end:today(),offset:0})),[data,setData]=useState(null),[selected,setSelected]=useState(null),[detail,setDetail]=useState(null),[offset,setOffset]=useState(0),[error,setError]=useState('');
 useEffect(()=>{let live=true;setData(null);setError('');client.rpc('pitacco_local_service_history',{p_store:storeId,p_start:query.start,p_end:query.end,p_offset:query.offset}).then(({data,error})=>{if(!live)return;if(error||!Array.isArray(data?.rows)){setError(error?.message||'Não foi possível consultar o histórico.');return}setData(data)}).catch(()=>{if(live)setError('Não foi possível consultar o histórico.')});return()=>{live=false}},[client,storeId,query]);
 useEffect(()=>{let live=true;setDetail(null);if(!selected)return;client.rpc('pitacco_local_service_history_detail',{p_store:storeId,p_tab:selected,p_offset:offset}).then(({data,error})=>{if(!live)return;if(error||data?.id!==selected||!Array.isArray(data?.orders)){setError(error?.message||'Não foi possível consultar a comanda.');return}setDetail(data)}).catch(()=>{if(live)setError('Não foi possível consultar a comanda.')});return()=>{live=false}},[client,storeId,selected,offset]);
 function search(e){e.preventDefault();setSelected(null);setOffset(0);setQuery({start,end,offset:0})}
 return <section className="panel" aria-label="Histórico de mesas e comandas">
 <div className="line"><h3>Histórico de comandas</h3><button type="button" className="secondary" onClick={onBack}>Voltar às mesas</button></div>
 <form onSubmit={search}><label>De<input type="date" required value={start} onChange={e=>setStart(e.target.value)}/></label><label>Até<input type="date" required min={start} value={end} onChange={e=>setEnd(e.target.value)}/></label><button type="submit">Consultar</button></form>
 <small>Período de encerramento, horário de Brasília. Até 91 dias por consulta.</small>
 {error&&<p role="alert">{error}</p>}
 {data&&<><p>{data.total_count} comandas encerradas no período.</p>{!data.rows.length&&<p>Nenhuma comanda encontrada.</p>}{data.rows.map(t=><button type="button" className="secondary" key={t.tab_id} aria-pressed={selected===t.tab_id} onClick={()=>{setSelected(t.tab_id);setOffset(0);setError('')}}><strong>{t.label}</strong> · {t.status==='closed'?'Encerrada':'Cancelada'} · {date(t.ended_at)}{t.settled_amount!=null?' · '+money(t.settled_amount)+' · '+(labels[t.method]||t.method):''}</button>)}<div className="line"><button type="button" disabled={query.offset===0} onClick={()=>{setSelected(null);setQuery(q=>({...q,offset:Math.max(0,q.offset-25)}))}}>Anterior</button><button type="button" disabled={query.offset+25>=Number(data.total_count)} onClick={()=>{setSelected(null);setQuery(q=>({...q,offset:q.offset+25}))}}>Próxima</button></div></>}
 {detail?.id===selected&&detail&&<section className="panel" aria-label="Comanda encerrada"><h4>{detail.label}</h4><p>Aberta em {date(detail.opened_at)} · encerrada em {date(detail.ended_at)}</p>{detail.settlement?<><p>Consumo no fechamento: {money(detail.settlement.base_amount)}</p><p>Ajuste de pagamento: {money(detail.settlement.adjustment)}</p><p>Taxa de serviço: {money(detail.settlement.service_amount)}</p><p><strong>Total recebido no fechamento: {money(detail.settlement.amount)}</strong> · {labels[detail.settlement.method]||detail.settlement.method}</p></>:<p>Sem liquidação registrada.</p>}
 {detail.settlement&&<LocalServiceRefund key={storeId+':'+selected} client={client} storeId={storeId} tabId={selected} settlement={detail.settlement}/>}
 <p><small>Os valores do recebimento original são preservados; abaixo está a situação atual dos pedidos.</small></p>
 {detail.orders.map(o=><div key={o.id} className="panel"><strong>#{o.id.slice(0,8)} · {money(o.total)}</strong><p>{o.status==='cancelled'?'Cancelado':o.preparation_status||o.status} · {o.paid?'Recebimento registrado':'Sem recebimento'}</p>{Array.isArray(o.items)&&o.items.map((item,i)=><p key={i}>{item.quantity} × {item.name}{Array.isArray(item.modifiers)&&item.modifiers.map((m,j)=><small key={j} style={{display:'block',paddingLeft:12}}>{typeof m==='string'?m:m?.name||''}</small>)}</p>)}</div>)}
 {Number(detail.orders_count)>25&&<div className="line"><button type="button" disabled={offset===0} onClick={()=>setOffset(n=>Math.max(0,n-25))}>Anterior</button><button type="button" disabled={offset+25>=Number(detail.orders_count)} onClick={()=>setOffset(n=>n+25)}>Próxima</button></div>}</section>}
 </section>
}
