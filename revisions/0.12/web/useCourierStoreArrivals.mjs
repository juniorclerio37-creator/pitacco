import {useEffect,useState} from 'react';
const empty=new Map();
export {ownCourierArrival} from './courierStoreArrival.mjs';
export function useCourierStoreArrivals(client,storeId){
 const [result,setResult]=useState(null);
 useEffect(()=>{
  if(!client||!storeId)return;
  let live=true,running=false;
  async function refresh(){
   if(!live||running||document.visibilityState==='hidden')return;
   running=true;
   try{
    const {data,error}=await client.rpc('pitacco_merchant_courier_store_arrivals',{p_store:storeId});
    if(live)setResult({storeId,rows:new Map(!error&&Array.isArray(data)?data.filter(r=>r?.order_id&&r?.delivery_id&&r?.courier_id).map(r=>[r.order_id,r]):[])});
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
