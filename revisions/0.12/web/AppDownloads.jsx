import React,{useEffect,useState} from 'react';
import {WINDOWS_DOWNLOAD_PAGE,COURIER_APP_URL,discoverPublicOrdersApk,downloadRelease,releaseDate,discoverPublicWindowsInstaller,downloadPublicWindowsInstaller} from './appReleases.mjs';
import {Monitor, Bike, Smartphone, TabletSmartphone, Download, Share2, ExternalLink, ShieldCheck} from 'lucide-react';
import './app-releases.css';

export default function AppDownloads({client}){
 const [releases,setReleases]=useState(null),[retry,setRetry]=useState(0);
 const [busy,setBusy]=useState(''),[error,setError]=useState('');
 const [publicWindows,setPublicWindows]=useState(null),[checkingWindows,setCheckingWindows]=useState(true);
 useEffect(()=>{
  let live=true;
  setReleases(null);setError('');
  client.from('pitacco_app_releases').select('id,app,version,filename,notes,requirements,recommended,published_at,sha256,channel,distribution_source,external_download_url')
   .eq('state','published').eq('channel','stable').then(({data,error})=>{
    if(!live)return;
    if(error){setError('Não foi possível consultar os downloads.');setReleases([]);}
    else setReleases(data);
   });
  return()=>{live=false;};
 },[client,retry]);
 useEffect(()=>{
  let live=true;
  setCheckingWindows(true);
  discoverPublicWindowsInstaller().then(installer=>{if(live)setPublicWindows(installer)})
   .catch(()=>{if(live)setPublicWindows(null)})
   .finally(()=>{if(live)setCheckingWindows(false)});
  return()=>{live=false};
 },[retry]);
 async function downloadPublic(installer){
  try{downloadPublicWindowsInstaller(installer)}
  catch(e){setError(e.message||'Não foi possível baixar o aplicativo Windows.')}
 }
 async function download(row){
  setBusy(row.id);setError('');
  try{await downloadRelease(client,row);}
  catch(error){setError(error.message);}
  finally{setBusy('');}
 }
 const [shared,setShared]=useState('');
 async function share(app){
  const url=app==='windows'?WINDOWS_DOWNLOAD_PAGE:COURIER_APP_URL;
  setError('');setShared('');
  try {
   if(navigator.share)await navigator.share({title:app==='windows'?'Pitacco Windows':'Pitacco Entregador',url});
   else if(navigator.clipboard){await navigator.clipboard.writeText(url);setShared(app);}
   else throw Error('Compartilhamento indisponível');
  }catch(error){if(error.name!=='AbortError')setError('Não foi possível compartilhar. Copie o endereço exibido no cartão do aplicativo.');}
 }
 const [ordersApk,setOrdersApk]=useState(null),[checkingOrders,setCheckingOrders]=useState(true);
 useEffect(()=>{let live=true;setCheckingOrders(true);discoverPublicOrdersApk().then(data=>{if(live)setOrdersApk(data)}).catch(()=>{if(live)setOrdersApk(null)}).finally(()=>{if(live)setCheckingOrders(false)});return()=>{live=false}},[retry]);
 const dateLine=value=>value&&Number.isFinite(Date.parse(value))?' · Publicado em '+releaseDate(value)+' (Brasília)':' · Data de publicação indisponível';
 function heading(Icon,title,subtitle,platform){
  return <div className="release-app-header"><div className="release-app-art" aria-hidden="true"><Icon strokeWidth={1.7}/></div><div className="release-app-heading"><h3>{title}</h3><p>{subtitle}</p></div><span className="release-platform">{platform}</span></div>;
 }
 return <div className="app-releases release-modern">
  <p className="release-intro">Baixe e compartilhe os aplicativos oficiais do Pitacco.</p>
  {error&&<div className="panel release-status"><p role="alert">{error}</p><button type="button" className="secondary" onClick={()=>setRetry(retry+1)}>Atualizar downloads</button></div>}
  {!releases&&<p className="release-status" role="status">Consultando versões oficiais…</p>}
  {[['windows','Pitacco Windows','Baixar Pitacco Windows',Monitor,'Gestor de pedidos','Windows'],['android','Pitacco Entregador','Baixar para Android',Bike,'Rotas e recebimentos','Android']].map(([app,title,action,Icon,subtitle,platform])=>{
   const row=releases?.find(release=>release.app===app);
   const official=app==='windows'&&publicWindows&&(!row||Date.parse(publicWindows.published_at)>=Date.parse(row.published_at));
   return <section className="panel release-app-card" key={app}>{heading(Icon,title,subtitle,platform)}
    {app==='windows'&&<p className="release-description">Gerencie os pedidos no computador, com impressão automática e alertas em tempo real.</p>}
    {row&&!official&&<><div className="release-meta"><p>Versão {row.version}{dateLine(row.published_at)}{row.recommended?' · Atualização recomendada':''}</p>{row.requirements&&<p>{row.requirements}</p>}</div>
     {row.notes&&<p className="release-notes release-description">{row.notes}</p>}
     <details className="release-integrity"><summary><ShieldCheck size={18}/> Verificar integridade do arquivo</summary><code>{row.sha256}</code></details>
     <button className="release-primary" type="button" disabled={!!busy} onClick={()=>void download(row)}><Download size={19}/>{busy===row.id?'Preparando download…':action}</button></>}
    {app==='windows'&&official&&<>
     <div className="release-meta"><p>{publicWindows.version?'Versão '+publicWindows.version:'Versão não informada no catálogo'}{dateLine(publicWindows.published_at)}</p></div>
     <button className="release-primary" type="button" disabled={!!busy} onClick={()=>void downloadPublic(publicWindows)}><Download size={19}/>Baixar Pitacco Windows</button>
    </>}
    {app==='windows'&&releases&&!row&&!publicWindows&&!checkingWindows&&!error&&
     <p>Nenhum instalador Windows disponível no momento.</p>}
    {app==='android'&&releases&&!row&&!error&&<p>O aplicativo Android ainda não foi publicado no canal estável.</p>}
    {app==='windows'&&<div className="release-detail release-actions">
     <a className="release-secondary" href={WINDOWS_DOWNLOAD_PAGE} target="_blank" rel="noopener noreferrer"><ExternalLink size={18}/>Página de download</a>
     <button type="button" className="secondary release-secondary" onClick={()=>void share('windows')}><Share2 size={18}/>{shared==='windows'?'Link copiado':'Compartilhar download'}</button>
     <p className="release-url">{WINDOWS_DOWNLOAD_PAGE}</p>
    </div>}
    {app==='android'&&<div className="release-detail release-actions">
     <a className="release-secondary" href={COURIER_APP_URL} target="_blank" rel="noopener noreferrer"><ExternalLink size={18}/>Abrir Pitacco Entregador</a>
     <button type="button" className="secondary release-secondary" onClick={()=>void share('android')}><Share2 size={18}/>{shared==='android'?'Link copiado':'Compartilhar acesso'}</button>
     <p className="release-url">{COURIER_APP_URL}</p>
    </div>}
   </section>;
  })}
  <section className="panel release-app-card">{heading(TabletSmartphone,'Pitacco Pedidos','Celular e tablet','Android')}<p className="release-description">Gerencie pedidos, confirme preparo e aloque entregadores. A impressão automática permanece no computador Windows vinculado.</p>{ordersApk?<><div className="release-meta"><p>Versão {ordersApk.version}{dateLine(ordersApk.published_at)}</p><p><Smartphone size={16}/> Android 8 ou superior</p></div><a className="release-primary" href={ordersApk.url} download={ordersApk.filename} rel="noopener noreferrer"><Download size={19}/>Baixar Pitacco Pedidos</a></>:<p role="status">{checkingOrders?'Consultando APK oficial…':'APK oficial ainda não publicado.'}</p>}</section>
 </div>;
}
