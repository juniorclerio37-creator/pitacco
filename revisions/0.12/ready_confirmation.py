"""Apply optional kitchen confirmation after all merchant overlays."""
from pathlib import Path
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
s="import {ReadyConfirmationSetting,ReadyConfirmationDialog} from './ReadyConfirmation.jsx';\nimport {readyFingerprint} from './readyConfirmation.mjs';\n"+s
def change(old,new,count=1):
 global s
 assert s.count(old)==count, f'Unexpected ready confirmation anchor {old[:100]}: {s.count(old)}'
 s=s.replace(old,new)
anchor=" const createRequest=useRef("
change(anchor,""" const [readyCheck,setReadyCheck]=useState(null),[readyError,setReadyError]=useState('');
 const readyLock=useRef(false);
 useEffect(()=>{setReadyCheck(null);setReadyError('')},[storeId,view]);
"""+anchor)
anchor=" async function act(fn)"
change(anchor,""" async function markReadyAndDispatch(order){
  if(order.source==='99food'){
   const result=await rpc('pitacco_99food_request_preparation',{p_order:order.id,p_action:'ready'});
   if(result?.status==='review')throw Error('A ação 99Food precisa de reconciliação. Não reenvie.');
   if(!['queued','claimed','confirmed'].includes(result?.status))throw Error('Ação 99Food não confirmada.');
   return; // Only the trusted worker commits readiness; no client-side dispatch.
  }
  await rpc('set_order_preparation',{p_order:order.id,p_status:'ready'});
  // Server retains the store mode, own-fleet, hold, eligibility and advisory-lock checks.
  // A failed dispatch attempt must never undo a successful kitchen-ready transition.
  if(manager&&deliveryRows.some(d=>d.order_id===order.id&&d.logistics_provider==='loja'&&d.status==='pendente'&&!d.courier_id)){
   try{await rpc('auto_assign_delivery',{s:storeId});}catch{/* The server scheduler can retry. */}
  }
 }
 async function requestReady(id){
  if(readyLock.current||busy||readyCheck)return;
  readyLock.current=true;
  await act(async()=>{
   const order=orders.find(o=>o.id===id&&o.store_id===storeId);
   if(!order||order.status!=='accepted'||stage(order)!=='preparing')throw Error('Pedido não está mais em preparo.');
   const enabled=await rpc('pitacco_store_ready_confirmation',{p_store:storeId});
   if(enabled===false){await markReadyAndDispatch(order);return;}
   if(enabled!==true)throw Error('Não foi possível consultar a conferência da loja.');
   setReadyError('');setReadyCheck({id,storeId,fingerprint:readyFingerprint(order)});
  });
  readyLock.current=false;
 }
 async function confirmReady(){
  if(readyLock.current||busy||!readyCheck||readyCheck.storeId!==storeId)return;
  const order=orders.find(o=>o.id===readyCheck.id&&o.store_id===storeId);
  if(!order||order.status!=='accepted'||stage(order)!=='preparing'){setReadyCheck(null);setError('Pedido não está mais em preparo.');return;}
  if(readyFingerprint(order)!==readyCheck.fingerprint){setReadyCheck({...readyCheck,fingerprint:readyFingerprint(order)});setReadyError('Os itens mudaram. Confira novamente.');return;}
  readyLock.current=true;setBusy(true);setReadyError('');
  try{await markReadyAndDispatch(order);setReadyCheck(null);}
  catch(e){setReadyError(e.message||'Não foi possível confirmar o pedido.');}
  finally{readyLock.current=false;setBusy(false);}
 }
"""+anchor)
change("onReady={id=>act(()=>rpc('set_order_preparation',{p_order:id,p_status:'ready'}))}","onReady={requestReady}")
change("onClick={()=>act(()=>rpc('set_order_preparation',{p_order:o.id,p_status:'ready'}))}","onClick={()=>requestReady(o.id)}")
change("{settingsTab==='Aceite de pedidos'&&<>","{settingsTab==='Aceite de pedidos'&&<><ReadyConfirmationSetting key={storeId} client={client} storeId={storeId}/>")
anchor=" {paymentOrder&&"
change(anchor,""" {readyCheck&&readyCheck.storeId===storeId&&orders.some(o=>o.id===readyCheck.id&&o.store_id===storeId)&&<ReadyConfirmationDialog key={readyCheck.id} order={orders.find(o=>o.id===readyCheck.id)} number={publicOrderNumber(orders.find(o=>o.id===readyCheck.id),orderBadges.find(b=>b.order_id===readyCheck.id))} busy={busy} error={readyError} onCancel={()=>setReadyCheck(null)} onConfirm={confirmReady}/>}
"""+anchor)
p.write_text(s,encoding='utf-8')
