import React,{useEffect,useRef,useState} from 'react';
import {marketplaceBrandDraft,prepareMarketplaceLogo} from './marketplaceBrand.mjs';

// Mount with a key that includes store and connection identity. Only mount
// after the authorized backend adapter supplies a verified current revision.
// onSave must independently authorize, decode, hash and persist a new revision.
export default function MarketplaceBrandEditor({connection,canEdit=false,onSave}){
 const [name,setName]=useState(connection?.name||'');
 const [logoAction,setLogoAction]=useState('keep');
 const [preparedLogo,setPreparedLogo]=useState(null);
 const [preview,setPreview]=useState('');
 const [busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const fileRef=useRef(null),operation=useRef(0),mounted=useRef(false),inFlight=useRef(false);
 const editable=canEdit===true&&typeof onSave==='function'&&Boolean(connection?.id&&connection?.store_id&&connection?.revision);
 const scope=String(connection?.store_id||'')+':'+String(connection?.id||'')+':'+String(connection?.revision||'');
 const scopeRef=useRef(scope);scopeRef.current=scope;
 useEffect(()=>{mounted.current=true;return()=>{mounted.current=false;operation.current++;}},[]);
 useEffect(()=>{
  operation.current++;inFlight.current=false;setName(connection?.name||'');setLogoAction('keep');setPreparedLogo(null);
  setBusy(false);setError('');setNotice('');if(fileRef.current)fileRef.current.value='';
 },[scope]);
 useEffect(()=>{
  if(!preparedLogo){setPreview('');return;}
  const url=URL.createObjectURL(preparedLogo.file);setPreview(url);
  return()=>URL.revokeObjectURL(url);
 },[preparedLogo]);
 async function pick(file){
  if(!editable||!file||inFlight.current)return;
  const seq=++operation.current,start=scopeRef.current;
  setPreparedLogo(null);setLogoAction('keep');setBusy(true);setError('');setNotice('');inFlight.current=true;
  try{
   const image=await prepareMarketplaceLogo(file);
   if(!mounted.current||seq!==operation.current||start!==scopeRef.current)return;
   setPreparedLogo(image);setLogoAction('replace');
  }catch(e){if(mounted.current&&seq===operation.current&&start===scopeRef.current){setError(e.message||'Não foi possível validar a imagem.');if(fileRef.current)fileRef.current.value='';}}
  finally{if(mounted.current&&seq===operation.current&&start===scopeRef.current){setBusy(false);inFlight.current=false;}}
 }
 function selectAction(action){
  if(!editable||inFlight.current)return;
  operation.current++;setPreparedLogo(null);setLogoAction(action);setError('');setNotice('');
  if(fileRef.current)fileRef.current.value='';
 }
 async function save(e){
  e.preventDefault();if(!editable||inFlight.current)return;
  const seq=++operation.current,start=scopeRef.current;
  setBusy(true);setError('');setNotice('');inFlight.current=true;
  try{
   const draft=marketplaceBrandDraft({name,logoAction,preparedLogo});
   const result=await onSave({storeId:connection.store_id,connectionId:connection.id,expectedRevision:connection.revision,...draft});
   if(!mounted.current||seq!==operation.current||start!==scopeRef.current)return;
   if(result?.connectionId!==connection.id||typeof result?.revision!=='string'||!result.revision||result.revision===connection.revision)throw Error('Não foi possível confirmar a nova revisão.');
   setNotice('Identidade visual salva.');setPreparedLogo(null);setLogoAction('keep');if(fileRef.current)fileRef.current.value='';
  }catch(e){if(mounted.current&&seq===operation.current&&start===scopeRef.current)setError(e.message||'Não foi possível salvar a marca.');}
  finally{if(mounted.current&&seq===operation.current&&start===scopeRef.current){setBusy(false);inFlight.current=false;}}
 }
 return <form onSubmit={save} aria-label="Identidade visual da conta">
  <h4>Identidade visual da conta</h4>
  <p>O nome e o logotipo desta conta serão usados nos novos pedidos, sem alterar o cardápio digital da loja.</p>
  <label>Nome comercial<input value={name} maxLength={200} required disabled={!editable||busy} onChange={e=>setName(e.target.value)}/></label>
  <label>Logotipo (JPG, PNG ou WebP, até 5 MB)<input ref={fileRef} type="file" accept="image/jpeg,image/png,image/webp" disabled={!editable||busy} onChange={e=>void pick(e.target.files?.[0])}/></label>
  {logoAction==='replace'&&preview&&<img src={preview} alt="Prévia do novo logotipo" style={{maxWidth:160,maxHeight:100,objectFit:'contain'}}/>}
  {logoAction==='keep'&&connection?.logo_url&&<img src={connection.logo_url} alt="Logotipo atual da conta" style={{maxWidth:160,maxHeight:100,objectFit:'contain'}}/>}
  {logoAction==='remove'&&<p>Os novos pedidos usarão somente o nome comercial.</p>}
  {logoAction!=='keep'&&<button type="button" className="secondary" disabled={!editable||busy} onClick={()=>selectAction('keep')}>Manter logotipo atual</button>}
  {logoAction!=='remove'&&(connection?.logo_url||connection?.has_logo||preparedLogo)&&<button type="button" className="secondary" disabled={!editable||busy} onClick={()=>selectAction('remove')}>Remover logotipo dos novos pedidos</button>}
  {!editable&&<p role="status">Edição indisponível até a autorização da conta e da revisão.</p>}
  <button disabled={!editable||busy} type="submit">{busy?'Processando…':'Salvar identidade visual'}</button>
  {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 </form>;
}
