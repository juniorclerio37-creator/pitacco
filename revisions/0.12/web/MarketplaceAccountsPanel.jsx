import React,{useEffect,useState,useRef} from 'react';
import {marketplaceBrandName} from './marketplaceBrand.mjs';
const slotNames=['Conta principal','Conta secundária 1','Conta secundária 2'];
const states={authorized:'Autorizada',paused:'Pausada',pending:'Aguardando autorização'};
function Account({client,connection,onSaved}){
 const [name,setName]=useState(connection.name||''),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const running=useRef(false);
 async function save(e){
  e.preventDefault();if(running.current||!connection.revision)return;
  running.current=true;setBusy(true);setError('');
  try{
   const r=await client.rpc('pitacco_marketplace_brand_edit_v2',{p_store:connection.store_id,p_connection:connection.id,
    p_expected:connection.revision,p_name:marketplaceBrandName(name),p_logo_action:'keep'});
   if(r.error||typeof r.data!=='string'||r.data===connection.revision)throw Error('Não foi possível confirmar a alteração. Atualize as contas.');
   onSaved();
  }catch(e){setError(e.message||'Não foi possível salvar.')}finally{running.current=false;setBusy(false)}
 }
 return <div className="panel"><strong>{connection.name||slotNames[connection.slot-1]}</strong><p>{states[connection.state]||'Indisponível'}</p>
  <small>{connection.external_shop_id}</small>
  {connection.revision&&['authorized','paused'].includes(connection.state)&&<form onSubmit={save}>
   <label>Nome comercial<input required maxLength={200} value={name} disabled={busy} onChange={e=>setName(e.target.value)}/></label>
   <button type="submit" disabled={busy||name===connection.name}>{busy?'Salvando…':'Salvar nome comercial'}</button>
  </form>}
  <p>{connection.has_logo?'Logotipo cadastrado.':'Sem logotipo individual.'} Envio de nova imagem ainda indisponível.</p>
  {error&&<p role="alert">{error}</p>}
 </div>
}
export default function MarketplaceAccountsPanel({client,storeId,provider,manager}){
 const [rows,setRows]=useState(null),[refresh,setRefresh]=useState(0);
 useEffect(()=>{let live=true;setRows(null);if(manager&&client&&storeId)Promise.resolve(client.rpc('pitacco_marketplace_accounts_v2',{p_store:storeId,p_provider:provider})).then(r=>{
  if(!live||r.error||!Array.isArray(r.data))return;
  const slots=new Set();if(r.data.some(x=>!x||x.store_id!==storeId||x.provider!==provider||!Number.isInteger(x.slot)||x.slot<1||x.slot>3||slots.has(x.slot)||!slots.add(x.slot)||typeof x.id!=='string'))return;
  setRows(r.data);
 }).catch(()=>{});return()=>{live=false}},[client,storeId,provider,manager,refresh]);
 if(!manager||!rows)return null;
 return <section aria-label="Contas do marketplace"><h4>Contas do marketplace · {rows.length}/3</h4>
  {slotNames.map((label,i)=>{const c=rows.find(x=>x.slot===i+1);return <section key={i}><h5>{label}</h5>
   {c?<Account key={c.id+':'+c.revision} client={client} connection={c} onSaved={()=>setRefresh(x=>x+1)}/>:<p>Vaga disponível para futura autorização.</p>}
  </section>})}
  <button type="button" className="secondary" onClick={()=>setRefresh(x=>x+1)}>Atualizar contas</button>
 </section>
}
