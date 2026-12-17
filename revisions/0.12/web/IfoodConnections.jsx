import React,{useEffect,useRef,useState} from 'react';
import {ifoodConnectionCapacity} from './integrationAvailability.mjs';
import './marketplace-connections.css';
const labels={pending:'Em análise',awaiting:'Autorize sua loja',active:'Conectada',rejected:'Solicitação recusada — contate o suporte'};
export default function IfoodConnections({client,storeId,canRead,test=false}){
 const [rows,setRows]=useState([]),[requests,setRequests]=useState([]),[linking,setLinking]=useState(false),[ready,setReady]=useState(false),[merchant,setMerchant]=useState(''),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const generation=useRef(0),running=useRef(false);
 async function load(){
  const seq=++generation.current;setError('');
  try{
   const [c,l,r]=await Promise.all([client.rpc('pitacco_ifood_connections',{p_store:storeId}),client.rpc('pitacco_ifood_linking_status'),test?Promise.resolve({data:[]}):client.rpc('pitacco_ifood_central_requests',{p_store:storeId})]);
   if(c.error||l.error||r.error)throw c.error||l.error||r.error;
   if(!Array.isArray(c.data)||!Array.isArray(r.data)||typeof l.data!=='boolean')throw Error('Não foi possível confirmar os vínculos.');
   if(seq===generation.current){setRows(c.data||[]);setLinking(l.data===true);setRequests(r.data||[]);setReady(true)}
  }catch(e){if(seq===generation.current){setReady(false);setError(e.message||'Não foi possível consultar a integração.')}}
 }
 useEffect(()=>{setReady(false);setRows([]);setRequests([]);setMerchant('');setNotice('');if(canRead)load();const timer=canRead&&!test?setInterval(()=>{if(!running.current)load()},15000):null;return()=>{generation.current++;if(timer)clearInterval(timer)}},[client,storeId,canRead,test]);
 async function submit(e){
  e.preventDefault();if(running.current||!canRead||test||!ready||!linking||!capacity?.canRequest(merchant.trim()))return;running.current=true;setBusy(true);setError('');setNotice('');
  try{
   const r=await client.rpc('pitacco_ifood_central_request',{p_store:storeId,p_merchant:merchant.trim()});
   if(r.error)throw r.error;setMerchant('');setNotice('Solicitação recebida! Nossa equipe analisará seu pedido em até 24 horas.');await load();
  }catch(e){setError(e.message||'Não foi possível enviar a solicitação.')}
  finally{running.current=false;setBusy(false)}
 }
 const visible=rows.filter(row=>test?row.test_only:!row.test_only);
 const capacity=test?null:ifoodConnectionCapacity(rows,requests);
 return <section className="mc-shell" aria-label="Integração centralizada com iFood">
 <header className="mc-header"><span className="mc-brand mc-ifood">iFood</span><div><h3>Integração iFood</h3><p>{test?'Ambiente de homologação':'Conecte até três contas e acompanhe cada vínculo.'}</p></div></header>
 {!canRead&&<p>Somente o gestor pode gerenciar vínculos.</p>}
 {canRead&&<button type="button" className="secondary" disabled={busy} onClick={load}>Atualizar situação</button>}
 {canRead&&!ready&&!error&&<p role="status">Consultando vínculos…</p>}
 {canRead&&ready&&<>
 {capacity&&<div className="mc-capacity"><strong>{capacity.linked} de 3 contas vinculadas</strong><progress max={3} value={capacity.linked}/><small>{capacity.pending} solicitação(ões) em andamento · {capacity.available} vaga(s)</small></div>}
 {visible.map(row=><article className="mc-account" key={row.merchant_id}><div className="mc-line"><strong>{row.provider_name||'Loja iFood'}</strong><span className="mc-status" data-state={row.enabled?'active':'paused'}>{row.enabled?'Conectada':'Pausada'}</span></div><small className="mc-id">{row.merchant_id}</small><p>Identidade visual e configurações individuais na seção de contas.</p></article>)}
 {!test&&requests.filter(r=>!visible.some(v=>v.merchant_id===r.merchant_id&&r.state==='active')).map(r=><article className="mc-account" key={r.id}><div className="mc-line"><strong>Solicitação de vínculo</strong><span className="mc-status" data-state={r.state}>{labels[r.state]||'Status indisponível'}</span></div><small className="mc-id">{r.merchant_id}</small>{r.state==='pending'&&<p>Recebemos sua solicitação. A análise pelo Pitacco ocorrerá em até 24 horas.</p>}{r.state==='awaiting'&&<><p>Acesse o Portal do Parceiro e confira a permissão do Pitacco. Após autorizar, a conexão será verificada automaticamente.</p><a className="mc-link" href="https://portal.ifood.com.br/" target="_blank" rel="noopener noreferrer">Autorizar no iFood ↗</a></>}</article>)}
 {!test&&linking&&capacity&&<form className="mc-form" onSubmit={submit}><h4>{capacity.available===1&&capacity.linked===2?'Adicionar terceira conta':capacity.linked?'Adicionar outra conta':'Conectar loja'}</h4><label>Merchant ID do iFood<input required maxLength={36} pattern="[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}" placeholder="Identificador da loja" value={merchant} onChange={e=>setMerchant(e.target.value)}/></label><div className="mc-info">Análise pelo Pitacco em até 24 horas. Após a liberação, autorize o acesso no Portal do Parceiro.</div>{capacity.available===0&&<p>Limite atingido. Apenas solicitações existentes ou vínculos pausados podem ser retomados.</p>}<button disabled={busy||!capacity.canRequest(merchant.trim())}>{busy?'Enviando…':'Enviar solicitação'}</button></form>}
 {!test&&!linking&&<p>Novas solicitações estão temporariamente pausadas.</p>}
 {!test&&!capacity&&<p role="alert">Não foi possível confirmar as vagas.</p>}
 {test&&<p>Os vínculos de homologação são configurados separadamente no Portal do Desenvolvedor.</p>}
 </>}
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 </section>;
}
