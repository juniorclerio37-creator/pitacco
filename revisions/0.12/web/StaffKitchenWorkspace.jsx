import React,{useEffect,useRef,useState} from 'react';
import {readStaffKitchen,markStaffKitchenReady,readStaffHistory} from './staffKitchenClient.mjs';
import './staff-kitchen.css';
// Staged component; mount only after verified staff-identity routing.
function Modifiers({items,depth=0}){
 if(!Array.isArray(items)||depth>5||!items.length)return null;
 return <ul>{items.map((m,i)=><li key={i}>{m.group&&m.fraction?m.group+' '+m.fraction+': ':m.group?m.group+': ':m.quantity+' × '}{m.name}<Modifiers items={m.options} depth={depth+1}/></li>)}</ul>;
}
export default function StaffKitchenWorkspace({client,storeId,storeName,onExit,permissions=[]}){
 const [snapshot,setSnapshot]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false),[retry,setRetry]=useState(0);
 const scope=useRef(null),action=useRef(null);
 const [historySelected,setHistorySelected]=useState(false);
 const historyAllowed=permissions.includes('orders.history');
 const history=historyAllowed&&historySelected;
 const workspaceKey=history?'history':'kitchen';
 useEffect(()=>{
  const current={storeId,active:true,request:null};scope.current=current;
  setSnapshot(null);setError('');setBusy(false);action.current=null;
  async function read(){
   if(!current.active||current.request||document.visibilityState==='hidden')return;
   const controller=new AbortController();current.request=controller;
   const timeout=setTimeout(()=>controller.abort(),10000);
   try{
    const rows=await (history?readStaffHistory:readStaffKitchen)(client,storeId,controller.signal);
    if(current.active&&scope.current===current&&!controller.signal.aborted){setSnapshot({storeId,workspaceKey,rows});setError('')}
   }catch{
    if(current.active&&scope.current===current){setSnapshot(null);setError('Acesso ou conexão indisponível. Confirme suas permissões.')}
   }finally{clearTimeout(timeout);if(current.request===controller)current.request=null}
  }
  void read();const timer=setInterval(read,5000);
  const onVisible=()=>{if(document.visibilityState==='hidden'){setSnapshot(null);current.request?.abort()}else void read()};
  document.addEventListener('visibilitychange',onVisible);
  return()=>{current.active=false;current.request?.abort();clearInterval(timer);document.removeEventListener('visibilitychange',onVisible);if(scope.current===current)scope.current=null};
 },[client,storeId,retry,workspaceKey]);
 async function ready(row){
  const current=scope.current;
  if(!current||!current.active||current.storeId!==storeId||action.current)return;
  const ticket={};action.current=ticket;setBusy(true);
  try{await markStaffKitchenReady(client,storeId,row);if(scope.current===current){setSnapshot(null);setRetry(n=>n+1)}}
  catch{if(scope.current===current){setSnapshot(null);setError('Não foi possível confirmar o preparo. Atualize a lista.');}}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 const rows=snapshot?.storeId===storeId&&snapshot.workspaceKey===workspaceKey?snapshot.rows:null;
 return <main className="staff-kitchen" aria-label="Área restrita de pedidos">
 <div className="staff-kitchen-heading"><div><img src="/pitacco-windows-icon.svg" alt="Pitacco"/><div><strong>{storeName}</strong><small>{historyAllowed?'Pedidos · acesso individual':'Cozinha · acesso individual'}</small></div></div><button className="secondary" onClick={onExit}>Sair</button></div>
 <div className="staff-kitchen-toolbar"><h2>{history?'Histórico de pedidos':'Pedidos em preparo'}</h2><button className="secondary" disabled={busy} onClick={()=>setRetry(n=>n+1)}>Atualizar</button></div>
 {historyAllowed&&<div className="staff-kitchen-toolbar" aria-label="Visualização de pedidos"><button className="secondary" disabled={busy} aria-pressed={!history} onClick={()=>setHistorySelected(false)}>Em preparo</button><button className="secondary" disabled={busy} aria-pressed={history} onClick={()=>setHistorySelected(true)}>Histórico</button></div>}
 {history&&<p>Últimos 30 dias · até 100 pedidos finalizados, cancelados ou recusados.</p>}
 {error&&<p role="alert">{error}</p>}
 {!rows&&!error&&<p role="status">Consultando pedidos autorizados…</p>}
 {rows&&!rows.length&&<p>{history?'Nenhum pedido no histórico.':'Nenhum pedido em preparo ou pronto.'}</p>}
 <div className="staff-kitchen-grid">{rows?.map(row=><article key={row.id} className="staff-kitchen-card">
 <div className="staff-kitchen-toolbar"><h3>#{row.number}</h3><span>{history?(row.status==='cancelled'?'Cancelado':row.status==='rejected'?'Recusado':'Concluído'):row.stage==='ready'?'Pronto':'Em preparo'}</span></div>
 {row.scheduled_release_at&&<p>Preparo liberado em: {new Date(row.scheduled_release_at).toLocaleString('pt-BR')}</p>}
 {history&&<p>{new Date(row.created_at).toLocaleString('pt-BR')}</p>}
 {!history&&row.items.map((item,i)=><div key={i} className="staff-kitchen-item"><strong>{item.quantity} × {item.name}</strong><Modifiers items={item.options}/>{item.notes&&<p>Observação: {item.notes}</p>}</div>)}
 {!history&&row.can_mark_ready===true&&row.stage==='preparing'&&<button disabled={busy} onClick={()=>{if(window.confirm('Confirmar que este pedido está pronto?'))void ready(row)}}>Marcar pronto</button>}
 </article>)}</div>
 </main>
}
