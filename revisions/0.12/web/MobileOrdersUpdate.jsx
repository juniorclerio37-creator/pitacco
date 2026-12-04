import React,{useCallback,useEffect,useRef,useState} from 'react';
import {Download,RefreshCw} from 'lucide-react';
import {compareOrdersVersions,discoverOrdersUpdate} from './ordersAppUpdate.mjs';
import {ORDERS_DOWNLOAD_PAGE} from './appReleases.mjs';

export function useOrdersAppUpdate(){
 const native=typeof window!=='undefined'?window.PitaccoPedidosUpdater:null;
 const installedApp=typeof window!=='undefined'&&Boolean(window.PitaccoPedidosNative?.postMessage);
 const [installed,setInstalled]=useState(null),[latest,setLatest]=useState(null),[checking,setChecking]=useState(false),[installing,setInstalling]=useState(false),[status,setStatus]=useState('');
 const inFlight=useRef(false),lastCheck=useRef(0),live=useRef(true);
 const refresh=useCallback(async()=>{
  if(inFlight.current)return;
  inFlight.current=true;setChecking(true);setStatus('');
  try{
   const release=await discoverOrdersUpdate();
   if(live.current){setLatest(release);lastCheck.current=Date.now();if(!release)setStatus('Nenhuma atualização oficial com integridade verificada disponível.');}
  }catch{if(live.current){setLatest(null);setStatus('Não foi possível verificar as versões oficiais. Tente novamente.');}}
  finally{inFlight.current=false;if(live.current)setChecking(false);}
 },[]);
 useEffect(()=>{
  live.current=true;
  const listener=e=>{
   const value=String(e.data||'');
   if(value.startsWith('version:')){setInstalled(value.slice(8));return;}
   const states={
    'update:downloading':'Baixando e conferindo o APK oficial…',
    'update:verified':'Arquivo validado. Confirme a instalação no Android.',
    'update:permission':'Autorize a instalação de atualizações nas configurações do Android.',
    'update:installer':'Confirme a instalação na tela do Android.',
    'update:postponed':'Atualização adiada. Você pode instalar depois.',
    'update:busy':'Uma atualização já está em andamento.',
    'update:current':'A versão já está instalada.'
   };
   if(value.startsWith('update:error:')){setInstalling(false);setStatus(value.slice(13));return;}
   if(states[value]){setStatus(states[value]);setInstalling(['update:downloading','update:verified','update:busy'].includes(value));}
  };
  if(native?.postMessage){
   native.addEventListener('message',listener);
   native.postMessage('version');
  }
  if(installedApp)void refresh();
  const timer=setInterval(()=>{if(installedApp&&document.visibilityState==='visible'&&Date.now()-lastCheck.current>=6*60*60*1000)void refresh();},15*60*1000);
  return()=>{live.current=false;clearInterval(timer);native?.removeEventListener?.('message',listener);};
 },[native,installedApp,refresh]);
 const available=Boolean(latest&&installed&&compareOrdersVersions(latest.version,installed)===1);
 const install=()=>{if(!available||!native?.postMessage||installing)return;setInstalling(true);setStatus('Confirme a atualização.');try{native.postMessage('install:'+JSON.stringify(latest));}catch{setInstalling(false);setStatus('Não foi possível iniciar a atualização.');}};
 return {installedApp,native:Boolean(native?.postMessage),installed,latest,available,checking,installing,status,refresh,install};
}
export function OrdersUpdateBanner({update,onOpen}){
 if(!update.available)return null;
 return <section className="orders-update-banner" role="status"><div><strong>Nova versão do Pitacco Pedidos</strong><small>Versão {update.latest.version} disponível</small></div><button type="button" className="secondary" onClick={onOpen}><Download size={16}/> Atualizar</button></section>;
}
export function OrdersUpdateSettings({update}){
 if(!update.installedApp)return null;
 const debug=update.installed?.endsWith('-teste');
 return <section className="orders-device-panel orders-update-panel" aria-label="Atualizações do aplicativo">
  <h3>Atualizações do aplicativo</h3>
  <p>{update.installed?'Versão instalada: '+update.installed:update.native?'Consultando versão instalada…':'Versão anterior à atualização interna'}</p>
  {debug?<p>APK de homologação. Atualizações de produção não são instaladas neste ambiente.</p>:!update.native?<p>Para ativar a atualização interna pela primeira vez, abra {ORDERS_DOWNLOAD_PAGE} no navegador do Android e instale o APK oficial sobre o aplicativo existente.</p>:update.available?<p><strong>Nova versão {update.latest.version} disponível.</strong></p>:update.latest&&update.installed&&compareOrdersVersions(update.latest.version,update.installed)!==null?<p>Seu aplicativo está atualizado.</p>:null}
  {update.status&&<p role="status">{update.status}</p>}
  {!debug&&update.available&&<button type="button" className="primary" disabled={update.installing} onClick={update.install}><Download size={18}/> {update.installing?'Atualizando…':'Baixar e instalar atualização'}</button>}
  <button type="button" className="secondary" disabled={update.checking||update.installing} onClick={()=>void update.refresh()}><RefreshCw size={16}/> {update.checking?'Consultando…':'Verificar atualizações'}</button>
 </section>;
}
