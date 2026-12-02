import React,{useEffect,useRef,useState} from 'react';
import {PackageCheck} from 'lucide-react';
import {readyCount,readyItems} from './readyConfirmation.mjs';
import './ready-confirmation.css';

export function ReadyConfirmationSetting({client,storeId}){
 const [enabled,setEnabled]=useState(null),[error,setError]=useState(''),[saving,setSaving]=useState(false);
 const active=useRef(false);
 useEffect(()=>{
  active.current=true;
  let live=true;
  setEnabled(null);setError('');
  client.rpc('pitacco_store_ready_confirmation',{p_store:storeId}).then(({data,error})=>{
   if(!live)return;
   if(error)throw error;
   if(typeof data!=='boolean')throw Error('Configuração indisponível.');
   setEnabled(data);
  }).catch(e=>{if(live)setError(e.message||'Não foi possível consultar a configuração.')});
  return()=>{live=false;active.current=false;};
 },[client,storeId]);
 async function save(value){
  setSaving(true);setError('');
  try{
   const {data,error}=await client.rpc('pitacco_save_store_ready_confirmation',{p_store:storeId,p_enabled:value});
   if(error)throw error;
   if(data!==value)throw Error('Alteração não confirmada.');
   if(active.current)setEnabled(data);
  }catch(e){if(active.current)setError(e.message||'Não foi possível salvar.')}
  finally{if(active.current)setSaving(false);}
 }
 return <section className="panel ready-confirmation-setting">
  <label className="ready-confirmation-toggle"><span><strong>Conferência de pedido pronto</strong><small>Solicitar uma confirmação dos itens antes de marcar o pedido como pronto.</small></span><input type="checkbox" role="switch" aria-label="Conferência de pedido pronto" checked={enabled===true} disabled={enabled===null||saving} onChange={e=>save(e.target.checked)}/></label>
  {enabled===null&&!error&&<small>Carregando configuração…</small>}{saving&&<small role="status">Salvando…</small>}{error&&<p role="alert">{error}</p>}
 </section>;
}
export function ReadyConfirmationDialog({order,number,busy,error,onCancel,onConfirm}){
 const dialog=useRef(null);
 useEffect(()=>{const el=dialog.current;if(el&&!el.open)el.showModal();return()=>{if(el?.open)el.close()}},[]);
 const items=readyItems(order),total=readyCount(items);
 return <dialog ref={dialog} className="ready-confirmation-dialog" aria-labelledby="ready-confirm-title" onCancel={e=>{e.preventDefault();if(!busy)onCancel()}}>
  <div className="ready-confirmation-icon"><PackageCheck size={32} aria-hidden="true"/></div>
  <h2 id="ready-confirm-title">Tudo pronto?</h2>
  <p className="ready-confirmation-number">Pedido #{number}</p>
  <strong className="ready-confirmation-count">{total===null?'Confira os itens':total+' '+(total===1?'item':'itens')}</strong>
  <p>Todos os itens deste pedido foram preparados e conferidos?</p>
  {items.length?<ul className="ready-confirmation-items">{items.map((item,i)=><li key={i}><b>{item.quantity===null?'—':item.quantity+'x'}</b><span>{item.name}</span></li>)}</ul>:<p role="status">Itens indisponíveis. Confira os detalhes do pedido antes de confirmar.</p>}
  {error&&<p role="alert">{error}</p>}
  <div className="ready-confirmation-actions"><button type="button" className="secondary" autoFocus disabled={busy} onClick={onCancel}>Ainda não</button><button type="button" className="primary" disabled={busy} onClick={onConfirm}>{busy?'Confirmando…':'Sim, está pronto'}</button></div>
 </dialog>;
}
