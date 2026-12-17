import React,{useEffect,useState} from 'react';
import './marketplace-connections.css';
import {review99State,review99Labels} from './marketplace99Review.mjs';
import MarketplaceBrandEditor from './MarketplaceBrandEditor.jsx';
import {saveMarketplaceBrandFromPanel} from './marketplaceBrandUpload.mjs';
const slotNames=['Conta principal','Conta secundária 1','Conta secundária 2'];
const states={authorized:'Autorizada',paused:'Pausada',pending:'Solicitação em andamento'};
function Account({client,connection,review,onSaved}){
 const is99=connection.provider==='99food',state=is99?review99State(connection,review):connection.state;
 const editable=Boolean(connection.revision&&['authorized','paused'].includes(connection.state));
 return <div className="mc-account"><div className="mc-line"><strong>{connection.name||slotNames[connection.slot-1]}</strong><span className="mc-status" data-state={state}>{(is99?review99Labels[state]:states[state])||'Indisponível'}</span></div>
  <small className="mc-id">{connection.external_shop_id}</small>
  {is99&&state==='pending'&&<p className="mc-info">Análise pelo Pitacco em até 24 horas.</p>}
  {is99&&['generating','invite_failed'].includes(state)&&<p className="mc-info">O Pitacco está preparando sua autorização. Atualizamos esta tela automaticamente.</p>}
  {is99&&state==='expired'&&<p className="mc-info">Seu convite expirou. Solicite ao suporte a emissão de um novo convite.</p>}
  {is99&&state==='awaiting'&&<><p>Seu convite está disponível. Entre na 99Food, escolha este estabelecimento e confirme a permissão.</p><a className="mc-link mc-link-99" href={review.authorization_url} target="_blank" rel="noopener noreferrer">Autorizar no 99Food ↗</a><small>Após autorizar, aguarde a verificação e vinculação final pelo Pitacco.</small></>}
  {is99&&state==='rejected'&&<p className="mc-info">Entre em contato com o suporte para revisar a solicitação. Esta vaga continua reservada.</p>}
  {editable&&<details><summary>Personalizar identidade da loja</summary><MarketplaceBrandEditor connection={connection} canEdit onSave={async draft=>{const saved=await saveMarketplaceBrandFromPanel(client,connection,draft);onSaved();return saved;}}/></details>}
  {connection.has_logo&&<p>Logotipo individual cadastrado.</p>}
 </div>
}
export default function MarketplaceAccountsPanel({client,storeId,provider,manager}){
 const [rows,setRows]=useState(null),[refresh,setRefresh]=useState(0),[reviews,setReviews]=useState({}),[reviewError,setReviewError]=useState(false),[loadError,setLoadError]=useState(false),[notice,setNotice]=useState('');
 const [shop,setShop]=useState(''),[requestBusy,setRequestBusy]=useState(false),[requestError,setRequestError]=useState('');
 useEffect(()=>{setShop('');setRequestError('');setNotice('')},[storeId,provider]);
 async function request99(e){e.preventDefault();if(requestBusy||provider!=='99food'||!rows||rows.length>=3||! /^[1-9][0-9]{0,18}$/.test(shop.trim()))return;setRequestBusy(true);setRequestError('');try{const r=await client.rpc('pitacco_marketplace_99food_request_v2',{p_store:storeId,p_shop:shop.trim()});if(r.error||typeof r.data!=='string')throw Error('Não foi possível confirmar a solicitação.');setShop('');setNotice('Solicitação recebida. Análise pelo Pitacco em até 24 horas.');setRefresh(x=>x+1)}catch(e){setRequestError(e.message||'Não foi possível solicitar.')}finally{setRequestBusy(false)}}
 useEffect(()=>{let live=true,running=false;setRows(null);setReviews({});setReviewError(false);setLoadError(false);
  async function load(){if(!manager||!client||!storeId||running)return;running=true;
   try{
    const r=await client.rpc('pitacco_marketplace_accounts_v2',{p_store:storeId,p_provider:provider});
    if(!live)return;
    if(r.error||!Array.isArray(r.data))throw Error();
    const slots=new Set();if(r.data.some(x=>!x||x.store_id!==storeId||x.provider!==provider||!Number.isInteger(x.slot)||x.slot<1||x.slot>3||slots.has(x.slot)||!slots.add(x.slot)||typeof x.id!=='string'))throw Error();
    if(provider==='99food'){
     try{const v=await client.rpc('pitacco_merchant_99food_review_v2',{p_store:storeId});if(v.error||!Array.isArray(v.data))throw Error();if(!live)return;const ids=new Set(r.data.map(x=>x.id));if(v.data.some(x=>!x||!ids.has(x.id)))throw Error();setReviews(Object.fromEntries(v.data.map(x=>[x.id,x])));setReviewError(false)}
     catch{if(live){setReviews({});setReviewError(true)}}
    }
    if(live){setRows(r.data);setLoadError(false)}
   }catch{if(live){setRows(null);setReviews({});setLoadError(true)}}finally{running=false}
  }
  void load();const timer=manager&&provider==='99food'?setInterval(load,15000):null;
  return()=>{live=false;if(timer)clearInterval(timer)};
 },[client,storeId,provider,manager,refresh]);
 if(!manager)return null;
 if(!rows)return <section className="mc-shell"><p role="status">{loadError?'Não foi possível consultar as contas.':'Consultando contas…'}</p>{loadError&&<button type="button" onClick={()=>setRefresh(x=>x+1)}>Tentar novamente</button>}</section>;
 return <section className="mc-shell" aria-label="Contas do marketplace"><header className="mc-header"><span className={"mc-brand "+(provider==='99food'?'mc-99':'mc-ifood')}>{provider==='99food'?'99Food':'iFood'}</span><div><h4>{provider==='99food'?'Suas lojas 99Food':'Identidade das contas iFood'}</h4><p>{rows.length} de 3 contas cadastradas</p></div></header>
  {slotNames.map((label,i)=>{const c=rows.find(x=>x.slot===i+1);return <section key={i} className="mc-shell"><h4>{label}</h4>
   {c?<Account key={c.id+':'+c.revision} client={client} connection={c} review={reviews[c.id]} onSaved={()=>setRefresh(x=>x+1)}/>:<p className="mc-info">Nenhuma conta registrada neste espaço.</p>}
  </section>})}
  {provider==='99food'&&rows.length<3&&<form className="mc-form" onSubmit={request99}><h4>Adicionar loja 99Food</h4>
   <label>Identificador da loja na 99Food<input required inputMode="numeric" maxLength={19} value={shop} onChange={e=>setShop(e.target.value)}/></label>
   <button disabled={requestBusy||! /^[1-9][0-9]{0,18}$/.test(shop.trim())}>{requestBusy?'Enviando…':'Enviar solicitação'}</button>
   <div className="mc-info">Análise pelo Pitacco em até 24 horas. A operação depende da autorização oficial e da homologação do vínculo.</div>
  </form>}
  {reviewError&&<p role="status">Não foi possível atualizar a análise das solicitações da 99Food.</p>}
  {notice&&<p role="status">{notice}</p>}
  {requestError&&<p role="alert">{requestError}</p>}
  <button type="button" className="secondary" onClick={()=>setRefresh(x=>x+1)}>Atualizar contas</button>
 </section>
}
