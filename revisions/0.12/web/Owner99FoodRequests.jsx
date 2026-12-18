import React,{useEffect,useRef,useState} from 'react';
import './marketplace-connections.css';
import {valid99Invitation} from './marketplace99Review.mjs';
const labels={pending:'Em análise',generating:'Gerando convite',invite_failed:'Geração não confirmada',expired:'Convite expirado',awaiting:'Aguardando lojista',rejected:'Recusada',authorized:'Autorização registrada',active:'Conectada',paused:'Pausada'};
function status(r){return r.state==='authorized'?(r.verified&&r.scope_enabled?'active':r.verified?'paused':'authorized'):r.state==='pending'?(r.review_state||'pending'):r.state}
export default function Owner99FoodRequests({client,stores=[]}){
 const [rows,setRows]=useState(null),[error,setError]=useState(''),[notice,setNotice]=useState(''),[filter,setFilter]=useState('all'),[drafts,setDrafts]=useState({}),[busy,setBusy]=useState(false),[refresh,setRefresh]=useState(0),[enrollment,setEnrollment]=useState(null);
 const running=useRef(false);
 useEffect(()=>{let alive=true,loading=false;async function load(){if(loading||running.current)return;loading=true;try{const r=await client.rpc('pitacco_owner_99food_requests_v2');if(r.error||!Array.isArray(r.data))throw Error();if(alive){setRows(r.data);setError('')}try{const e=await client.rpc('pitacco_owner_99food_enrollment_status_v2');if(alive)setEnrollment(!e.error&&Array.isArray(e.data)?Object.fromEntries(e.data.map(x=>[x.id,x])):null)}catch{if(alive)setEnrollment(null)}}catch{if(alive){setError('Não foi possível consultar as solicitações.');setRows(null);setEnrollment(null)}}finally{loading=false}}load();const timer=setInterval(load,15000);return()=>{alive=false;clearInterval(timer)}},[client,refresh]);
 async function autoInvite(r){
  if(running.current||!window.confirm('Você conferiu o Shop ID e a titularidade da loja? O Pitacco solicitará um convite oficial à 99Food.'))return;
  running.current=true;setBusy(true);setNotice('');setError('');
  try{const result=await client.rpc('pitacco_owner_99food_invite_v2',{p_connection:r.id});if(result.error||result.data!==true)throw Error();setNotice('Geração solicitada. O botão do lojista será liberado quando a 99Food devolver um convite válido.')}
  catch{setNotice('Não foi possível solicitar a geração. Atualize a fila ou utilize a opção manual.')}
  finally{running.current=false;setBusy(false);setRefresh(x=>x+1)}
 }
 async function review(r,action){
  const url=action==='awaiting'?(drafts[r.id]||'').trim():null;
  if(running.current||action==='awaiting'&&!valid99Invitation(url))return;
  if(!window.confirm(action==='awaiting'?'Você conferiu a titularidade e copiou o convite do aplicativo Pitacco de produção na 99Food?':'Recusar esta solicitação? A vaga permanecerá reservada até nova análise.'))return;
  running.current=true;setBusy(true);setNotice('');setError('');
  try{const result=await client.rpc('pitacco_owner_99food_review_v2',{p_connection:r.id,p_action:action,p_authorization_url:url});if(result.error||result.data!==true)throw Error();setDrafts(x=>({...x,[r.id]:''}));setNotice(action==='awaiting'?'Convite liberado no painel do lojista.':'Solicitação recusada.');}
  catch{setNotice('Não foi possível confirmar a decisão. Atualize a fila antes de tentar novamente.')}
  finally{running.current=false;setBusy(false);setRefresh(x=>x+1)}
 }
 const visible=rows?.filter(r=>filter==='all'||status(r)===filter);
 return <section className="mc-shell" aria-label="Solicitações comerciais 99Food">
 <header className="mc-header"><span className="mc-brand mc-99">99Food</span><div><h3>Solicitações comerciais</h3><p>Revise os vínculos de produção por estabelecimento.</p></div></header>
 <div className="mc-capacity"><strong>{rows?.filter(r=>status(r)==='pending').length??'—'} em análise</strong><small>{rows?.filter(r=>status(r)==='awaiting').length??'—'} aguardando autorização do lojista</small></div>
 <div className="mc-info">Confira o Shop ID e aprove a análise para gerar um convite oficial automaticamente. Após o aceite do lojista, use o AppShopID abaixo ao vincular o estabelecimento no portal da 99Food. O Pitacco verifica a autorização oficial antes de ativar a operação.</div>
 <div className="mc-line"><label>Filtrar <select value={filter} onChange={e=>setFilter(e.target.value)}><option value="all">Todas</option>{Object.entries(labels).map(([key,label])=><option key={key} value={key}>{label}</option>)}</select></label><button type="button" className="secondary" disabled={busy} onClick={()=>setRefresh(x=>x+1)}>Atualizar</button></div>
 {error?<p role="alert">{error}</p>:rows===null?<p role="status">Consultando solicitações…</p>:visible.length===0?<p>Nenhuma solicitação neste filtro.</p>:visible.map(r=><article className="mc-account" key={r.id}>
 <div className="mc-line"><strong>{stores.find(s=>s.id===r.store_id)?.name||r.store_id}</strong><span className="mc-status" data-state={status(r)}>{labels[status(r)]||'Situação não confirmada'}</span></div>
 <small>Conta {r.slot} · ID da loja na 99Food</small><code className="mc-id">{r.external_shop_id}</code>
 <button type="button" className="secondary" onClick={()=>navigator.clipboard.writeText(r.external_shop_id).then(()=>setNotice('Shop ID copiado.')).catch(()=>setNotice('Selecione o ID manualmente.'))}>Copiar Shop ID</button>
 {(r.state==='pending'||enrollment?.[r.id]?.result==='prepared')&&<div className="mc-info"><strong>AppShopID · Código de vinculação Pitacco</strong><code className="mc-id" style={{overflowWrap:'anywhere'}}>{r.id}</code><small>Use este código no campo de ID do estabelecimento no seu sistema, no portal da 99Food.</small><button type="button" className="secondary" onClick={()=>navigator.clipboard.writeText(r.id).then(()=>setNotice('AppShopID copiado.')).catch(()=>setNotice('Selecione o ID manualmente.'))}>Copiar AppShopID</button></div>}
 {r.state==='pending'&&<><button type="button" disabled={busy||status(r)==='generating'} onClick={()=>autoInvite(r)}>{status(r)==='generating'?'Gerando convite…':status(r)==='awaiting'||status(r)==='expired'?'Gerar novo convite':status(r)==='invite_failed'?'Tentar gerar novamente':'Aprovar e gerar convite'}</button>
 {status(r)==='invite_failed'&&<p role="status">A geração não foi confirmada. Tente novamente ou use o convite manual.</p>}
 <details><summary>Alternativa: usar convite manual</summary><a className="mc-link mc-link-99" href="https://developer-food.99app.com/pt-BR/home" target="_blank" rel="noopener noreferrer">Abrir Portal do Desenvolvedor 99Food ↗</a>
 <label>Link oficial de autorização<input type="url" autoComplete="off" maxLength={4096} placeholder="https://…99app.com/…" value={drafts[r.id]||''} onChange={e=>setDrafts(x=>({...x,[r.id]:e.target.value}))}/></label>
 <button type="button" disabled={busy||!valid99Invitation((drafts[r.id]||'').trim())} onClick={()=>review(r,'awaiting')}>{status(r)==='awaiting'?'Atualizar convite':'Aprovar análise e liberar convite'}</button></details>
 {status(r)!=='rejected'&&<button type="button" className="secondary" disabled={busy} onClick={()=>review(r,'rejected')}>Recusar solicitação</button>}
 {status(r)==='awaiting'&&<div className="mc-info"><strong>Vincular no portal da 99Food</strong><p>Após o lojista autorizar, use o AppShopID informado acima.</p><div className="mc-line"><a className="mc-link mc-link-99" href="https://developer-food.99app.com/pt-BR/home" target="_blank" rel="noopener noreferrer">Abrir portal 99Food ↗</a></div>{enrollment===null?<small>Verificação automática ainda não confirmada neste ambiente.</small>:enrollment[r.id]?.result==='checking'?<small role="status">Verificação oficial em andamento.</small>:enrollment[r.id]?.result==='unconfirmed'?<small role="status">Vínculo ainda não confirmado. O Pitacco tentará novamente automaticamente.</small>:<small role="status">Aguardando verificação oficial automática. Não é necessário cadastrar as credenciais na VPS.</small>}</div>}</>}
 </article>)}
 {notice&&<p role="status">{notice}</p>}
 </section>
}

