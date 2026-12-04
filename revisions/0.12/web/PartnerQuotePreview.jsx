import React,{useEffect,useRef,useState} from 'react';
import {Bike,Clock3,Truck} from 'lucide-react';
import {previewQuotes,partnerNames} from './partner-quote-preview.mjs';
import './partner-quote-preview.css';
const money=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
export default function PartnerQuotePreview({client,storeId,orderId,onAssignOwn,assignmentBusy=false}){
 const [data,setData]=useState(null),[loading,setLoading]=useState(false),[filter,setFilter]=useState('all'),[sort,setSort]=useState('price'),[selected,setSelected]=useState(null),[now,setNow]=useState(Date.now),[notice,setNotice]=useState('');
 const scope=storeId+':'+orderId,revision=useRef(0),active=useRef(false),busy=useRef(false);
 async function refresh(requestNew=false){
  if(busy.current)return;
  busy.current=true;
  const ticket=++revision.current;setLoading(true);setSelected(null);setNotice('');if(!requestNew)setData(null);
  try{
   if(requestNew){
    const result=await client.functions.invoke('integration-delivery-merchant-quote',{body:{store_id:storeId,order_id:orderId}});
    if(!active.current||ticket!==revision.current)return;
    const state=result.data?.state;
    setNotice(result.error?'Não foi possível consultar novas ofertas. Confira as ofertas vigentes antes de tentar novamente.':state==='updated'?'Cotações atualizadas.':state==='no_offers'?'Nenhuma nova oferta elegível retornada.':state==='unavailable'?'Nenhum parceiro habilitado para este pedido.':'Consulta não confirmada.');
   }
   const r=await client.rpc('pitacco_merchant_delivery_quote_preview',{p_store:storeId,p_order:orderId});
   if(active.current&&ticket===revision.current){
    if(!r.error&&r.data?.available===true&&r.data?.operational===false&&Array.isArray(r.data.quotes))setData({scope,result:r.data});else setData(null);
   }
  }catch{if(active.current&&ticket===revision.current){setData(null);setNotice('Consulta indisponível.')}}
  finally{if(active.current&&ticket===revision.current){busy.current=false;setLoading(false);setNow(Date.now())}}
 }
 useEffect(()=>{active.current=true;busy.current=false;setData(null);void refresh();return()=>{active.current=false;busy.current=false;revision.current++}},[client,scope]);
 useEffect(()=>{if(data?.scope!==scope)return;const timer=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(timer)},[data,scope]);
 if(data?.scope!==scope)return null;
 const all=previewQuotes(data.result,now),quotes=previewQuotes(data.result,now,filter,sort),choice=quotes.find(q=>q.quoteId===selected);
 return <section className="pqp" aria-label="Cotações de entrega parceira">
  <header><Truck size={18} aria-hidden="true"/><div><h4>Selecionar forma de entrega</h4><p>Priorize a equipe da loja ou compare as ofertas externas.</p></div></header>
  <div className="pqp-own">
   <div className="pqp-own-heading"><Bike size={22} aria-hidden="true"/><div><strong>Entregador próprio da loja</strong><p>{data.result.ownPriority===true?'Há entregador próprio marcado como disponível.':'Nenhum entregador próprio marcado como disponível no momento.'}</p></div><span className="pqp-priority">Prioridade</span></div>
   {typeof onAssignOwn==='function'&&<button type="button" className="primary" disabled={assignmentBusy} onClick={onAssignOwn}>Selecionar entregador próprio</button>}
  </div>
  <h4>Parceiros de entrega</h4>
  <p className="pqp-notice" role="status">Consulta apenas. Contratação ainda não liberada. Nenhuma cobrança será realizada.</p>
  <div className="pqp-filters">
   <label>Veículo da Lalamove<select value={filter} onChange={e=>{setFilter(e.target.value);setSelected(null)}}><option value="all">Todos</option><option value="bike">Bicicleta</option><option value="moto">Moto</option></select></label>
   <label>Ordenar por<select value={sort} onChange={e=>setSort(e.target.value)}><option value="price">Menor valor</option><option value="duration">Menor prazo</option></select></label>
  </div>
  {quotes.length===0?<p role="status">{all.length?'Nenhuma oferta para este veículo.':'Nenhuma cotação vigente registrada.'}</p>:<div className="pqp-grid">{quotes.map(q=><label className="pqp-offer" data-selected={q.quoteId===choice?.quoteId} key={q.quoteId}><div className="pqp-choice"><input type="radio" name={'partner-quote-'+orderId} checked={q.quoteId===choice?.quoteId} onChange={()=>setSelected(q.quoteId)}/><strong>{partnerNames[q.provider]}</strong></div><b className="pqp-price">{money.format(q.feeCents/100)}</b><span><Bike size={15} aria-hidden="true"/> {q.provider==='lalamove'?(q.vehicle==='bike'?'Bicicleta':'Moto'):'Entrega parceira'}{q.distanceMeters!==null?' · '+(q.distanceMeters/1000).toLocaleString('pt-BR')+' km':''}</span><span><Clock3 size={15} aria-hidden="true"/> {q.durationMinutes===null?'Prazo não informado':q.durationMinutes+' min'} · vence em {Math.ceil((q.expiresAt-now)/1000)}s</span></label>)}</div>}
  {choice&&<p className="pqp-selection" role="status">Oferta selecionada para comparação: <strong>{partnerNames[choice.provider]} · {money.format(choice.feeCents/100)}</strong>. Nenhuma contratação iniciada.</p>}
  {notice&&<p role="status">{notice}</p>}
  <button type="button" className="secondary" disabled={loading||typeof client.functions?.invoke!=='function'} onClick={()=>void refresh(true)}>{loading?'Consultando…':'Solicitar cotações aos parceiros'}</button>
  <button type="button" className="secondary" disabled={loading} onClick={()=>void refresh()}>Atualizar ofertas registradas</button>
 </section>
}
