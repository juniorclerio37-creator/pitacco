import React,{useEffect,useState} from 'react';
import {getStoreDeliveryPrint,setStoreDeliveryPrint} from './storeDeliveryPrintPreference.mjs';
export default function StoreDeliveryPrintSwitch({client,storeId,onValue}){
 const [enabled,setEnabled]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState('');
 useEffect(()=>{let live=true;setEnabled(null);setError('');setBusy(false);
  getStoreDeliveryPrint(client,storeId).then(value=>{if(live){setEnabled(value);onValue?.(value)}}).catch(()=>{if(live)setError('Não foi possível consultar esta configuração.')});
  return()=>{live=false};
 },[client,storeId]);
 async function change(value){
  setBusy(true);setError('');
  try{const saved=await setStoreDeliveryPrint(client,storeId,value);setEnabled(saved);onValue?.(saved)}
  catch{setError('Não foi possível salvar. Confira a conexão.')}
  finally{setBusy(false)}
 }
 return <div><label className="pitacco-receipt-switch"><input type="checkbox" checked={enabled===true} disabled={busy||enabled===null} onChange={e=>void change(e.target.checked)}/>Destacar entrega pela loja</label><small>Na nota padrão, em todos os dispositivos desta loja. Não altera a nota de cozinha.</small>{error&&<p role="alert">{error}</p>}</div>;
}
