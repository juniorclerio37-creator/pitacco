import {useEffect,useState} from 'react';
const empty=new Map();
// Read-only, store-scoped snapshot; discard stale responses on shop change.
// Only pending orders are returned by the RPC; no financial or physical return action.
export function useCourierQueueReturns(client,storeId){
 const [result,setResult]=useState(null);
 useEffect(()=>{
  if(!client||!storeId)return;
  let live=true,running=false;
  async function refresh(){
   if(!live||running||document.visibilityState==='hidden')return;
   running=true;
   try{
    const {data,error}=await client.rpc('pitacco_merchant_queue_returns',{p_store:storeId});
    if(live)setResult({storeId,rows:new Map(!error&&Array.isArray(data)?data.filter(r=>r?.order_id&&r?.delivery_id&&r?.request_id&&r?.returned_at).map(r=>[r.order_id,r]):[])});
   }catch{if(live)setResult({storeId,rows:new Map()});}
   finally{running=false}
  }
  void refresh();const timer=setInterval(refresh,3000);
  document.addEventListener('visibilitychange',refresh);
  window.addEventListener('focus',refresh);
  return()=>{live=false;clearInterval(timer);document.removeEventListener('visibilitychange',refresh);window.removeEventListener('focus',refresh)};
 },[client,storeId]);
 return result?.storeId===storeId?result.rows:empty;
}
export function queueReturnNotice(order,delivery,row,dispatchMode){
 if(!row||row.order_id!==order?.id||row.delivery_id!==delivery?.id||
 order.status!=='accepted'||order.preparation_status!=='ready'||
 delivery.logistics_provider!=='loja'||delivery.status!=='pendente'||delivery.courier_id||delivery.batch_id)return null;
 return {title:'Devolvido à fila pelo entregador',detail:['automatico','misto'].includes(dispatchMode)&&!delivery.manual_dispatch_hold?'Aguardando realocação automática':'Aguardando realocação manual'};
}
