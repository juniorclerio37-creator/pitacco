import React,{useEffect,useRef,useState} from 'react';
import {loadMobileAcceptance,changeMobileAcceptance} from './mobileAcceptance.mjs';
import {mobileNative} from './mobilePrintBridge.mjs';
export default function MobileAcceptance({client,storeId}){
 const [state,setState]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const live=useRef(false),lock=useRef(false);
 useEffect(()=>{if(!mobileNative())return;live.current=true;let running=false;
  async function refresh(){if(running||lock.current)return;running=true;try{const s=await loadMobileAcceptance(client,storeId);if(live.current){setState(s);setError('')}}catch(e){if(live.current){setState(null);setError(e.message||String(e))}}finally{running=false}}
  void refresh();const timer=setInterval(refresh,10000);return()=>{live.current=false;clearInterval(timer)};
 },[client,storeId]);
 async function change(){
  if(!state?.editable||lock.current)return;
  const automatic=state.mode!=='automatic';
  if(!window.confirm(automatic?'Ativar o aceite automático nas origens habilitadas desta loja?':'Desativar o aceite automático da loja?'))return;
  lock.current=true;setBusy(true);setError('');
  try{const next=await changeMobileAcceptance({client,storeId,automatic,isActive:()=>live.current});if(live.current)setState(next)}
  catch(e){if(live.current){setState(null);setError(e.message||String(e))}}
  finally{lock.current=false;if(live.current)setBusy(false)}
 }
 if(!mobileNative())return null;
 return <section className="orders-mobile-acceptance" aria-label="Aceite automático da loja">
 <strong>Aceite automático</strong>
 <p>{state?.editable?(state.mode==='mixed'?'Modo misto':state.mode==='automatic'?'Ativo':'Manual'):'Controle indisponível neste aparelho enquanto houver Windows vinculado/conectado ou status não confirmado.'}</p>
 <button type="button" role="switch" aria-label="Aceite automático da loja" aria-checked={state?.mode==='automatic'} disabled={!state?.editable||busy} onClick={()=>void change()}>{busy?'Salvando…':state?.mode==='automatic'?'Desativar':'Ativar'}</button>
 {error&&<p role="alert">{error}</p>}
 <small>Configuração única do servidor. Não ativa impressão automática no Android. Pedidos agendados continuam sujeitos às regras próprias de aceite.</small>
 </section>
}
