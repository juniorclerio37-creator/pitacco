import React,{useEffect,useRef,useState} from 'react';
import {mobileCall,mobileNative} from './mobilePrintBridge.mjs';
import {processMobilePrintJob} from './mobileAutomaticPrint.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
import {readPrintPreferences} from './printPreferences.mjs';
import {loadReceiptLogo} from './receiptBranding.mjs';
import {loadReceiptMenuUrl} from './receiptMenuQr.mjs';
export function androidRoutesReady(sectors,routes){
 return Array.isArray(sectors)&&sectors.length>0&&sectors.every(s=>routes?.[s.sector]?.address&&Number(routes[s.sector].width)===Number(s.width));
}
export default function MobileAutoPrintPanel({client,storeId,storeName,storeLogoPath,open}){
 const [snapshot,setSnapshot]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const live=useRef(false),running=useRef(false),paused=useRef(false);
 async function rpc(name,args){const {data,error}=await client.rpc(name,args);if(error)throw error;return data}
 async function read(){
  const enabled=await rpc('pitacco_android_print_enabled',{p_store:storeId});
  if(enabled!==true)return {pilot:false};
  const [device,binding,sectors,routes,connection,automatic]=await Promise.all([
   mobileCall('device'),client.from('print_devices').select('device_id,platform,bound_at').eq('store_id',storeId).maybeSingle(),
   client.from('print_sectors').select('sector,width').eq('store_id',storeId).eq('enabled',true),mobileCall('routes',{storeId}),
   rpc('pitacco_windows_connection',{p_store:storeId}),rpc('pitacco_auto_print_status',{p_store:storeId})]);
  if(binding.error||sectors.error)throw binding.error||sectors.error;
  return {pilot:true,device,binding:binding.data,sectors:sectors.data,routes,connection,automatic};
 }
 useEffect(()=>{
  if(!mobileNative())return;
  live.current=true;
  let active=true;
  async function tick(){
   if(!active||running.current||paused.current||document.visibilityState==='hidden')return;
   running.current=true;
   try{
    const state=await read();if(!active)return;setSnapshot(state);setError('');
    if(!state.pilot||state.binding?.platform!=='android'||state.binding.device_id!==state.device||!androidRoutesReady(state.sectors,state.routes))return;
    const isActive=()=>active&&!paused.current&&document.visibilityState!=='hidden';
    if(!isActive())return;
    const jobs=await rpc('claim_print_jobs',{p_store:storeId,p_device:state.device});
    for(const job of Array.isArray(jobs)?jobs:[]){
     if(!isActive())break;
     if(!state.routes[job.sector]?.address||Number(state.routes[job.sector].width)!==Number(job.width))continue;
     const result=await processMobilePrintJob({job,storeId,device:state.device,call:mobileCall,rpc,isActive,render:async j=>{
      const pref=readPrintPreferences(storeId);
      const [logoImage,menuUrl]=await Promise.all([pref.printLogo!==false?loadReceiptLogo(client,storeId,storeLogoPath):null,loadReceiptMenuUrl(client,storeId)]);
      return rasterReceipt(j,j.width,{...pref,storeName,logoImage,menuUrl});
     }});
     if(result==='uncertain'){if(active)setError('Impressão incerta. Confira o papel antes de solicitar outra via.');break}
    }
   }catch(e){if(active){setSnapshot(null);setError(e.message||'Fila indisponível.')}}
   finally{running.current=false}
  }
  void tick();const timer=setInterval(tick,5000);return()=>{active=false;live.current=false;clearInterval(timer)};
 },[client,storeId,storeName,storeLogoPath]);
 async function act(fn){
  if(running.current||paused.current)return;
  paused.current=true;setBusy(true);setError('');
  try{await fn();const next=await read();if(live.current)setSnapshot(next)}
  catch(e){if(live.current)setError(e.message||String(e))}
  finally{paused.current=false;if(live.current)setBusy(false)}
 }
 if(!mobileNative()||!open)return null;
 const own=snapshot?.binding?.platform==='android'&&snapshot?.binding?.device_id===snapshot?.device;
 const canBind=snapshot?.pilot===true&&!snapshot.binding&&['offline','not_detected'].includes(snapshot.connection?.status)&&androidRoutesReady(snapshot.sectors,snapshot.routes);
 return <section className="orders-mobile-acceptance" aria-label="Fila automática Android"><strong>Impressão automática neste Android</strong>
 <p>{!snapshot?.pilot?'Indisponível até autorização da loja no servidor.':own?(snapshot.connection?.status==='connected'?'Windows conectado. Este Android conclui somente os trabalhos já vinculados; novos pedidos aguardam transferência explícita pelo computador.':'Este Android é o responsável pela fila.'):snapshot.binding?'Outro dispositivo é responsável pela fila.':'Nenhum dispositivo vinculado.'}</p>
 {snapshot?.pilot&&<><p>Configure e teste os setores e larguras no aparelho. Somente pedidos novos após o vínculo entram na fila Android. Mantenha o app aberto para impressão automática.</p>
 <button disabled={busy||!canBind} onClick={()=>void act(async()=>{if(!window.confirm('Vincular este Android à impressão da loja? Nenhum Windows pode estar vinculado ou conectado.'))return;await rpc('pitacco_bind_android_print_device',{p_store:storeId,p_device:snapshot.device})})}>Vincular este Android</button>
 {own&&<><button disabled={busy||typeof snapshot.automatic!=='boolean'} onClick={()=>void act(()=>rpc('pitacco_set_auto_print',{p_store:storeId,p_enabled:!snapshot.automatic}))}>{snapshot.automatic?'Desativar impressão automática principal':'Ativar impressão automática principal'}</button><button className="secondary" disabled={busy} onClick={()=>void act(async()=>{if(window.confirm('Desvincular este Android? Trabalhos pendentes ou incertos impedem a troca.'))await rpc('pitacco_unbind_print_device',{p_store:storeId,p_device:snapshot.device})})}>Desvincular</button></>}</>}
 {error&&<p role="alert">{error}</p>}</section>
}
