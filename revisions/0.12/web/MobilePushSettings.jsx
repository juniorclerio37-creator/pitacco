import React,{useEffect,useRef,useState} from 'react';
import {mobileCall,mobileNative} from './mobilePrintBridge.mjs';
import {clearMobilePush,registerMobilePush,shouldRenewMobilePush} from './mobilePushRegistration.mjs';
// Mounted for the whole authenticated store, not only while settings are open.
export function useMerchantPush({client,storeId,userId,manager}){
 const [state,setState]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const scope=useRef(null),operation=useRef(null);
 const key=manager&&userId&&storeId?userId+':'+storeId:'';
 scope.current=key;
 useEffect(()=>{
  if(!key||!mobileNative())return;
  let live=true,reading=false,lastRenew=0;
  async function read(){
   if(!live||reading||operation.current||scope.current!==key||document.visibilityState==='hidden')return;
   reading=true;
   try{
    const current=await mobileCall('pushState');
    if(!live||scope.current!==key||operation.current)return;
    if((current?.storeId||current?.userId)&&(current.storeId!==storeId||current.userId!==userId)){
     await clearMobilePush(client,mobileCall);if(live&&scope.current===key)setState(null);return;
    }
    setState(current);
    if(!shouldRenewMobilePush(current,storeId,userId)||Date.now()-lastRenew<300000)return;
    lastRenew=Date.now();
    const ticket={key};operation.current=ticket;setBusy(true);
    try{
     const next=await registerMobilePush({client,call:mobileCall,storeId,userId,renewOnly:true,isActive:()=>live&&scope.current===key&&operation.current===ticket});
     if(live&&scope.current===key){setState(next);setError('')}
    }catch(e){if(live&&scope.current===key)setError(e.message||'Não foi possível renovar notificações.')}
    finally{if(operation.current===ticket){operation.current=null;setBusy(false)}}
   }catch{if(live&&scope.current===key)setState(null)}
   finally{reading=false}
  }
  void read();const timer=setInterval(read,30000);
  document.addEventListener('visibilitychange',read);
  return()=>{live=false;clearInterval(timer);document.removeEventListener('visibilitychange',read)};
 },[client,key]);
 async function change(enable){
  if(!key||operation.current)return;
  const ticket={key};operation.current=ticket;setBusy(true);setError('');
  try{
   if(enable){const next=await registerMobilePush({client,call:mobileCall,storeId,userId,isActive:()=>scope.current===key&&operation.current===ticket});if(scope.current===key)setState(next)}
   else{await clearMobilePush(client,mobileCall);if(scope.current===key)setState(null)}
  }catch(e){if(scope.current===key)setError(e.message||'Não foi possível configurar notificações.')}
  finally{if(operation.current===ticket){operation.current=null;setBusy(false)}}
 }
 async function clear(){
  scope.current='';
  // Invalidate in-flight native handshake; clear local delivery before sign-out.
  if(mobileNative())await clearMobilePush(client,mobileCall);
  setState(null);
 }
 const active=Boolean(key&&state?.storeId===storeId&&state?.userId===userId&&state?.registrationId&&state.expiresMs>Date.now());
 return {active,busy,error,change,clear};
}
export function MobilePushSettings({push}){
 if(!mobileNative())return null;
 return <section className="orders-mobile-acceptance" aria-label="Notificações de pedidos"><strong>Notificações em segundo plano</strong><p>{push.active?'Registro confirmado neste aparelho.':'Desativadas ou registro expirado.'}</p><button type="button" disabled={push.busy} onClick={()=>void push.change(!push.active)}>{push.busy?'Verificando…':push.active?'Desativar notificações':'Ativar notificações'}</button>{push.active&&<button type="button" className="secondary" disabled={push.busy} onClick={()=>void push.change(true)}>Renovar registro</button>}{push.error&&<p role="alert">{push.error}</p>}<small>O Android pode bloquear alertas após parada forçada, sem internet ou sem permissão. O registro é renovado automaticamente quando você usa o app, após sua autorização. Se ficar mais de 24 horas sem abrir, pode ser necessário reabri-lo.</small></section>;
}
