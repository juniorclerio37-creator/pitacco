import {useEffect,useMemo,useState} from 'react';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const providers=new Set(['99entrega','uber-direct','ifood-shipping','lalamove']);
const states=new Set(['searching','courier_on_way','courier_arrived','reassigning','checking','in_delivery','delivered','attention','ready_for_requote']);
const empty=new Map();
// Shared board reads a bounded batch; the backend is the sole source of verified
// state. Scope results to store + order set and never keep old tenant data.
export function usePartnerDeliveryCards(client,storeId,orders){
 const ids=useMemo(()=>[...new Set((orders||[]).filter(o=>o?.status==='accepted'&&uuid.test(o?.id||'')).map(o=>o.id))].sort().slice(0,100),[orders]);
 const key=ids.join(','),scope=storeId+':'+key;
 const [result,setResult]=useState(null);
 useEffect(()=>{
  let live=true,busy=false,unavailable=false;
  if(!client||!uuid.test(storeId||'')||!key)return;
  const requested=key.split(','),allowed=new Set(requested);
  async function refresh(){
   if(!live||busy||unavailable)return;
   busy=true;
   try{
    const r=await client.rpc('pitacco_merchant_partner_delivery_cards',{p_store:storeId,p_orders:requested});
    if(!live)return;
    if(r.error||!Array.isArray(r.data)){
     setResult({scope,rows:new Map()});
     if(['PGRST202','42883','42501'].includes(r.error?.code))unavailable=true;
     return;
    }
    const rows=new Map();
    for(const item of r.data){
     if(allowed.has(item?.order_id)&&item.snapshot?.verified===true&&providers.has(item.snapshot.provider)&&states.has(item.snapshot.state))rows.set(item.order_id,item.snapshot);
    }
    setResult({scope,rows});
   }catch{if(live)setResult({scope,rows:new Map()})}
   finally{busy=false}
  }
  const visible=()=>{if(document.visibilityState==='visible')void refresh()};
  void refresh();
  const timer=setInterval(visible,15000);
  document.addEventListener('visibilitychange',visible);
  window.addEventListener('focus',visible);
  return()=>{live=false;clearInterval(timer);document.removeEventListener('visibilitychange',visible);window.removeEventListener('focus',visible)};
 },[client,storeId,key,scope]);
 return result?.scope===scope?result.rows:empty;
}
