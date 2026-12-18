import React,{useEffect,useRef,useState} from 'react';
import {mobileCall} from './mobilePrintBridge.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
import {sendManualCopy} from './mobileManualCopy.mjs';
import {loadReceiptLogo} from './receiptBranding.mjs';
import {loadMarketplaceOrderReceiptLogo} from './marketplaceReceiptLogo.mjs';
import {loadReceiptMenuUrl} from './receiptMenuQr.mjs';
import {readPrintPreferences} from './printPreferences.mjs';
import {readStoreDeliveryPrintForJob} from './storeDeliveryPrintPreference.mjs';
export default function MobileManualCopy({client,storeId,storeName,storeLogoPath,target,onClose}){
 const [state,setState]=useState('idle'),[error,setError]=useState('');
 const live=useRef(true),lock=useRef(false);
 useEffect(()=>{live.current=true;return()=>{live.current=false}},[]);
 async function confirm(){
  if(lock.current||state!=='idle')return;lock.current=true;setState('sending');
  try{
   const state=await sendManualCopy({client,storeId,storeName,orderId:target.id,displayNumber:target.number,requestId:crypto.randomUUID(),call:mobileCall,render:rasterReceipt,isActive:()=>live.current,prepareOptions:async job=>{const preferences=readPrintPreferences(storeId);const [logoImage,menuUrl,marketplaceLogo]=await Promise.all([preferences.printLogo!==false?loadReceiptLogo(client,storeId,storeLogoPath):null,loadReceiptMenuUrl(client,storeId),preferences.printLogo!==false?loadMarketplaceOrderReceiptLogo(client,job):null]);const highlightStoreDelivery=await readStoreDeliveryPrintForJob(client,storeId);return {...preferences,printLogo:preferences.printLogo!==false,storeName,logoImage,marketplaceLogo,menuUrl,highlightStoreDelivery}}});
   if(live.current)setState(state==='submitted'?'submitted':'uncertain');
  }catch(e){if(live.current){setError(e.message||String(e));setState('error')}}
 }
 return <section className="panel orders-mobile-printers" role="dialog" aria-label="Emitir segunda via">
 <h3>Segunda via — pedido {target.number}</h3>
 <p>Uma única comanda será enviada à impressora principal deste aparelho. O Windows não receberá uma nova solicitação.</p>
 {state==='idle'&&<button type="button" onClick={confirm}>Confirmar segunda via</button>}
 {state==='sending'&&<p role="status">Enviando à impressora…</p>}
 {state==='submitted'&&<p role="status">Enviado. Confira o papel.</p>}
 {state==='uncertain'&&<p role="alert">Envio sem confirmação. Confira a impressora antes de solicitar outra via. Não haverá repetição automática.</p>}
 {state==='error'&&<p role="alert">{error}</p>}
 <button type="button" className="secondary" disabled={state==='sending'} onClick={onClose}>{state==='idle'?'Cancelar':'Fechar'}</button>
 </section>
}
