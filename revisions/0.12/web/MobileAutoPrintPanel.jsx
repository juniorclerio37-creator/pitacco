import React,{useEffect,useRef,useState} from 'react';
import {mobileCall,mobileNative} from './mobilePrintBridge.mjs';
import {processMobilePrintJob} from './mobileAutomaticPrint.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
import {readPrintPreferences} from './printPreferences.mjs';
import {readStoreDeliveryPrintForJob} from './storeDeliveryPrintPreference.mjs';
import {loadReceiptLogo} from './receiptBranding.mjs';
import {loadMarketplaceReceiptLogo} from './marketplaceReceiptLogo.mjs';
import {loadReceiptMenuUrl} from './receiptMenuQr.mjs';
const sectorLabels={balcao:'Impressão principal',pitacco_cozinha:'Impressão de cozinha'};
export function androidRoutesReady(sectors,routes){
 return Array.isArray(sectors)&&sectors.length>0&&sectors.every(s=>routes?.[s.sector]?.address&&Number(routes[s.sector].width)===Number(s.width));
}
export default function MobileAutoPrintPanel({client,storeId,storeName,storeLogoPath,open}){
 const [snapshot,setSnapshot]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const running=useRef(false),paused=useRef(false),current=useRef(null),generation=useRef(0),refresh=useRef(null);
 async function rpc(name,args){const {data,error}=await client.rpc(name,args);if(error)throw error;return data}
 async function read(){
  const enabled=await rpc('pitacco_android_print_enabled',{p_store:storeId});
  if(enabled!==true)return {pilot:false};
  const device=await mobileCall('device');
  const [config,routes]=await Promise.all([rpc('pitacco_device_print_config',{p_store:storeId,p_device:device}),mobileCall('routes',{storeId})]);
  if(!Array.isArray(config?.routes))throw Error('Configuração individual indisponível');
  return {pilot:true,device,config,routes:routes||{}};
 }
 function install(state){current.current=state;setSnapshot(state)}
 useEffect(()=>{
  if(!mobileNative())return;
  const epoch=++generation.current;let active=true,timer=null;
  const valid=()=>active&&generation.current===epoch;
  const schedule=()=>{
   clearTimeout(timer);
   if(valid()&&current.current?.config?.routes?.some(r=>r.enabled))timer=setTimeout(()=>void tick(false),5000);
  };
  async function tick(force){
   if(!valid()||running.current||paused.current){schedule();return}
   if(!force&&document.visibilityState==='hidden'){schedule();return}
   running.current=true;
   try{
    const state=await read();if(!valid())return;install(state);setError('');
    const sectors=state.config?.routes?.filter(r=>r.enabled)||[];
    if(!state.pilot||state.config.legacy_same_device||!sectors.length)return;
    if(!androidRoutesReady(sectors,state.routes)){setError('Confira as impressoras ativas deste aparelho. A fila não será consultada.');return}
    const isActive=()=>valid()&&!paused.current&&document.visibilityState!=='hidden';
    if(!isActive())return;
    const jobs=await rpc('pitacco_claim_device_print',{p_store:storeId,p_device:state.device});
    for(const job of Array.isArray(jobs)?jobs:[]){
     if(!isActive())break;
     if(!sectors.some(s=>s.sector===job.sector)||!state.routes[job.sector]?.address||Number(state.routes[job.sector].width)!==Number(job.width))continue;
     const result=await processMobilePrintJob({job,storeId,device:state.device,call:mobileCall,rpc,isActive,independent:true,render:async j=>{
      const pref=readPrintPreferences(storeId);
      if(j.sector==='pitacco_cozinha')return rasterReceipt(j,j.width,{});
      const [logoImage,menuUrl]=await Promise.all([pref.printLogo!==false?loadReceiptLogo(client,storeId,storeLogoPath):null,loadReceiptMenuUrl(client,storeId)]);
      const highlightStoreDelivery=await readStoreDeliveryPrintForJob(client,storeId);
      const marketplaceLogo=pref.printLogo===true?await loadMarketplaceReceiptLogo(client,j):null;
      return rasterReceipt(j,j.width,{...pref,storeName,logoImage,marketplaceLogo,menuUrl,highlightStoreDelivery});
     }});
     if(result==='uncertain'){if(valid())setError('Impressão incerta. Confira o papel antes de solicitar outra via.');break}
    }
   }catch(e){if(valid())setError(e.message||'Fila indisponível.')}
   finally{running.current=false;schedule()}
  }
  const changed=e=>{if(e.detail===storeId)void tick(true)};
  refresh.current=()=>void tick(true);
  window.addEventListener('pitacco-print-route-changed',changed);
  void tick(true);
  return()=>{active=false;clearTimeout(timer);window.removeEventListener('pitacco-print-route-changed',changed);refresh.current=null;current.current=null};
 },[client,storeId,storeName,storeLogoPath]);
 useEffect(()=>{if(open)refresh.current?.()},[open]);
 async function toggle(sector,enable){
  if(running.current||paused.current)return;
  const state=current.current,route=state?.routes?.[sector],epoch=generation.current;
  if(!state?.pilot||state.config?.legacy_same_device)return;
  if(enable){
   if(!route?.address||![58,80].includes(Number(route.width)))return;
   const warning=state.config.other_enabled?' Outros aparelhos já estão configurados para imprimir; poderão sair várias vias.':'';
   if(!window.confirm('Confirma que a impressora deste setor foi testada e o papel saiu corretamente?'+warning+' Ativar somente neste aparelho?'))return;
  }
  paused.current=true;setBusy(true);setError('');
  try{
   await rpc('pitacco_set_device_print_route',{p_store:storeId,p_device:state.device,p_platform:'android',p_sector:sector,p_width:Number(route?.width||state.config.routes.find(r=>r.sector===sector)?.width||80),p_enabled:enable,p_test_confirmed:enable});
   const next=await read();if(generation.current===epoch)install(next);
  }catch(e){if(generation.current===epoch)setError(e.message||String(e))}
  finally{paused.current=false;if(generation.current===epoch){setBusy(false);refresh.current?.()}}
 }
 if(!mobileNative()||!open)return null;
 return <section className="orders-mobile-acceptance" aria-label="Fila automática Android"><strong>Impressão automática neste aparelho</strong>
 <p>{snapshot?.pilot===false?'Indisponível até autorização da loja no servidor.':snapshot?.config?.legacy_same_device?'Este aparelho ainda utiliza o vínculo antigo. A migração deve ser concluída antes de ativar a fila individual.':'Cada aparelho possui suas próprias opções. Desativar aqui não altera a impressão dos demais.'}</p>
 {snapshot?.pilot&& !snapshot.config?.legacy_same_device&&<><p>Configure e teste cada impressora. Somente pedidos novos após a ativação entram na fila. Mantenha o aplicativo aberto para impressão automática.</p>
 {Object.entries(sectorLabels).map(([sector,label])=>{const enabled=snapshot.config.routes.some(r=>r.sector===sector&&r.enabled);return <div key={sector} className="line"><span>{label} · {enabled?'Ativada':'Desativada'}</span><button type="button" disabled={busy||(!enabled&&!snapshot.routes[sector]?.address)} onClick={()=>void toggle(sector,!enabled)}>{enabled?'Desativar':'Ativar'}</button></div>})}
 {snapshot.config.other_enabled&&<small>Outro aparelho está configurado para imprimir. Ative aqui somente se desejar uma via adicional.</small>}</>}
 {error&&<p role="alert">{error}</p>}</section>
}
