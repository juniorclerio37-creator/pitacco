import React,{useEffect,useRef,useState} from 'react';
import {Bike,Clock3,Truck} from 'lucide-react';
import {previewQuotes,partnerNames} from './partner-quote-preview.mjs';
import './partner-quote-preview.css';
const money=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
export default function PartnerQuotePreview({client,storeId,orderId}){
 const [data,setData]=useState(null),[loading,setLoading]=useState(false),[filter,setFilter]=useState('all'),[sort,setSort]=useState('price'),[selected,setSelected]=useState(null),[now,setNow]=useState(Date.now);
 const scope=storeId+':'+orderId,revision=useRef(0),active=useRef(false);
 async function refresh(){
  const ticket=++revision.current;setLoading(true);setData(null);setSelected(null);
  try{
   const r=await client.rpc('pitacco_merchant_delivery_quote_preview',{p_store:storeId,p_order:orderId});
   if(active.current&&ticket===revision.current&&!r.error&&r.data?.available===true&&r.data?.operational===false&&Array.isArray(r.data.quotes))setData({scope,result:r.data});
  }catch{/* Existing delivery workflow is unaffected. */}
  finally{if(active.current&&ticket===revision.current){setLoading(false);setNow(Date.now())}}
 }
 useEffect(()=>{active.current=true;setData(null);void refresh();return()=>{active.current=false;revision.current++}},[client,scope]);
 useEffect(()=>{if(data?.scope!==scope)return;const timer=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(timer)},[data,scope]);
 if(data?.scope!==scope)return null;
 const all=previewQuotes(data.result,now),quotes=previewQuotes(data.result,now,filter,sort),choice=quotes.find(q=>q.quoteId===selected);
 return <section className="pqp" aria-label="Cotações de entrega parceira">
  <header><Truck size={18} aria-hidden="true"/><div><h4>Comparar entregas parceiras</h4><p>Consulte ofertas registradas para este pedido.</p></div></header>
  <p className="pqp-notice" role="status">Consulta apenas. Contratação ainda não liberada. Nenhuma cobrança será realizada.</p>
  <div className="pqp-filters">
   <label>Veículo<select value={filter} onChange={e=>{setFilter(e.target.value);setSelected(null)}}><option value="all">Todos</option><option value="bike">Bicicleta</option><option value="moto">Moto</option></select></label>
   <label>Ordenar por<select value={sort} onChange={e=>setSort(e.target.value)}><option value="price">Menor valor</option><option value="duration">Menor prazo</option></select></label>
  </div>
  {quotes.length===0?<p role="status">{all.length?'Nenhuma oferta para este veículo.':'Nenhuma cotação vigente registrada.'}</p>:<div className="pqp-grid">{quotes.map(q=><label className="pqp-offer" data-selected={q.quoteId===choice?.quoteId} key={q.quoteId}><div className="pqp-choice"><input type="radio" name={'partner-quote-'+orderId} checked={q.quoteId===choice?.quoteId} onChange={()=>setSelected(q.quoteId)}/><strong>{partnerNames[q.provider]}</strong></div><b className="pqp-price">{money.format(q.feeCents/100)}</b><span><Bike size={15} aria-hidden="true"/> {q.vehicle==='bike'?'Bicicleta':'Moto'}{q.distanceMeters!==null?' · '+(q.distanceMeters/1000).toLocaleString('pt-BR')+' km':''}</span><span><Clock3 size={15} aria-hidden="true"/> {q.durationMinutes===null?'Prazo não informado':q.durationMinutes+' min'} · vence em {Math.ceil((q.expiresAt-now)/1000)}s</span></label>)}</div>}
  {choice&&<p className="pqp-selection" role="status">Oferta selecionada para comparação: <strong>{partnerNames[choice.provider]} · {money.format(choice.feeCents/100)}</strong>. Nenhuma contratação iniciada.</p>}
  <button type="button" className="secondary" disabled={loading} onClick={()=>void refresh()}>Atualizar ofertas registradas</button>
 </section>
}
