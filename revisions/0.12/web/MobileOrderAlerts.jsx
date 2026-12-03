import React,{useEffect,useRef,useState} from 'react';
import {mobileOrderAudio} from './mobileOrderAudio.mjs';
import {mobileCall,mobileNative} from './mobilePrintBridge.mjs';
const sources={bell:new URL('./mobile-order-audio/bell.wav',import.meta.url).href,voice:new URL('./mobile-order-audio/voice.ogg',import.meta.url).href};
export function useMobileOrderAlerts(storeId,enabled=true){
 const enabledRef=useRef(enabled);enabledRef.current=enabled;
 const queue=useRef(null),player=useRef(null),[error,setError]=useState('');
 useEffect(()=>{
  setError('');
  const current=mobileOrderAudio({claim:row=>mobileNative()?mobileCall('claimAlert',{storeId,orderId:row.id}):true,onError:()=>setError('Não foi possível tocar o alerta. Confira o volume e teste novamente.'),play:kind=>new Promise((resolve,reject)=>{
   const audio=new Audio(sources[kind]);player.current=audio;
   const done=err=>{clearTimeout(timeout);audio.onended=null;audio.onerror=null;if(player.current===audio)player.current=null;err?reject(err):resolve()};
   const timeout=setTimeout(()=>{audio.pause();done(Error('Áudio indisponível'))},12000);
   audio.onended=()=>done();audio.onerror=()=>done(Error('Áudio indisponível'));audio.play().catch(done);
  })});
  queue.current=current;
  return()=>{current.close();queue.current=null;player.current?.pause()};
 },[storeId]);
 return {error,announce:rows=>{if(enabledRef.current)queue.current?.announce(rows)},test:()=>{setError('');void queue.current?.test().catch(()=>{})}};
}
