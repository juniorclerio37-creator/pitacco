import React,{useEffect,useState} from 'react';
import './marketplace-connections.css';
import MarketplaceBrandEditor from './MarketplaceBrandEditor.jsx';
import {saveMarketplaceBrandFromPanel} from './marketplaceBrandUpload.mjs';
const slotNames=['Conta principal','Conta secundária 1','Conta secundária 2'];
const states={authorized:'Autorizada',paused:'Pausada',pending:'Solicitação em andamento'};
function Account({client,connection,onSaved}){
 const editable=Boolean(connection.revision&&['authorized','paused'].includes(connection.state));
 return <div className="mc-account"><div className="mc-line"><strong>{connection.name||slotNames[connection.slot-1]}</strong><span className="mc-status" data-state={connection.state}>{states[connection.state]||'Indisponível'}</span></div>
  <small className="mc-id">{connection.external_shop_id}</small>
  {editable&&<details><summary>Personalizar identidade da loja</summary><MarketplaceBrandEditor connection={connection} canEdit onSave={async draft=>{const saved=await saveMarketplaceBrandFromPanel(client,connection,draft);onSaved();return saved;}}/></details>}
  {connection.has_logo&&<p>Logotipo individual cadastrado.</p>}
 </div>
}
export default function MarketplaceAccountsPanel({client,storeId,provider,manager}){
 const [rows,setRows]=useState(null),[refresh,setRefresh]=useState(0);
 const [shop,setShop]=useState(''),[requestBusy,setRequestBusy]=useState(false),[requestError,setRequestError]=useState('');
 useEffect(()=>{setShop('');setRequestError('')},[storeId,provider]);
 async function request99(e){e.preventDefault();if(requestBusy||provider!=='99food'||!rows||rows.length>=3||! /^[1-9][0-9]{0,18}$/.test(shop.trim()))return;setRequestBusy(true);setRequestError('');try{const r=await client.rpc('pitacco_marketplace_99food_request_v2',{p_store:storeId,p_shop:shop.trim()});if(r.error||typeof r.data!=='string')throw Error('Não foi possível confirmar a solicitação.');setShop('');setRefresh(x=>x+1)}catch(e){setRequestError(e.message||'Não foi possível solicitar.')}finally{setRequestBusy(false)}}
 useEffect(()=>{let live=true;setRows(null);if(manager&&client&&storeId)Promise.resolve(client.rpc('pitacco_marketplace_accounts_v2',{p_store:storeId,p_provider:provider})).then(r=>{
  if(!live||r.error||!Array.isArray(r.data))return;
  const slots=new Set();if(r.data.some(x=>!x||x.store_id!==storeId||x.provider!==provider||!Number.isInteger(x.slot)||x.slot<1||x.slot>3||slots.has(x.slot)||!slots.add(x.slot)||typeof x.id!=='string'))return;
  setRows(r.data);
 }).catch(()=>{});return()=>{live=false}},[client,storeId,provider,manager,refresh]);
 if(!manager||!rows)return null;
 return <section className="mc-shell" aria-label="Contas do marketplace"><header className="mc-header"><span className={"mc-brand "+(provider==='99food'?'mc-99':'mc-ifood')}>{provider==='99food'?'99Food':'iFood'}</span><div><h4>{provider==='99food'?'Suas lojas 99Food':'Identidade das contas iFood'}</h4><p>{rows.length} de 3 contas cadastradas</p></div></header>
  {slotNames.map((label,i)=>{const c=rows.find(x=>x.slot===i+1);return <section key={i} className="mc-shell"><h4>{label}</h4>
   {c?<Account key={c.id+':'+c.revision} client={client} connection={c} onSaved={()=>setRefresh(x=>x+1)}/>:<p className="mc-info">Nenhuma conta registrada neste espaço.</p>}
  </section>})}
  {provider==='99food'&&rows.length<3&&<form className="mc-form" onSubmit={request99}><h4>Adicionar loja 99Food</h4>
   <label>Identificador da loja na 99Food<input required inputMode="numeric" maxLength={19} value={shop} onChange={e=>setShop(e.target.value)}/></label>
   <button disabled={requestBusy||! /^[1-9][0-9]{0,18}$/.test(shop.trim())}>{requestBusy?'Enviando…':'Enviar solicitação'}</button>
   <div className="mc-info">Análise pelo Pitacco em até 24 horas. A operação depende da autorização oficial e da homologação do vínculo.</div>
  </form>}
  {requestError&&<p role="alert">{requestError}</p>}
  <button type="button" className="secondary" onClick={()=>setRefresh(x=>x+1)}>Atualizar contas</button>
 </section>
}
