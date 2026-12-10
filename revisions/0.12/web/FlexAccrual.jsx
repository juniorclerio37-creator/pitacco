import React,{useEffect,useState} from 'react';
import {Receipt,RefreshCw} from 'lucide-react';
const money=v=>new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'}).format(Number(v)/100);
const date=v=>new Date(v).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'});
const day=v=>String(v||'').slice(0,10).split('-').reverse().join('/');
const endDay=v=>{const d=new Date(v+'T00:00:00Z');d.setUTCDate(d.getUTCDate()-1);return day(d.toISOString())};
const statusLabel={none:'Sem vencimentos em atraso',due_today:'Vence hoje',grace:'Em tolerância',overdue:'Vencida',blocked:'Bloqueada',plan_required:'Escolha de plano',activation_pending:'Ativação pendente'};
function useAccrual(client,storeId,owner,page=0,externalRevision=0){
 const [snapshot,setSnapshot]=useState(null),[error,setError]=useState(false),[revision,refresh]=useState(0);
 const scope=JSON.stringify([storeId,owner,page]);
 useEffect(()=>{
  let live=true,active=false,queued=false,debounce=null,channel=null;
  const request=async()=>{
   if(!live||document.visibilityState==='hidden')return;
   if(active){queued=true;return;} active=true;
   try{
    const {data,error}=await client.rpc(owner?'pitacco_owner_flex_live':'pitacco_flex_store_live',owner?{p_store:storeId||null,p_page:page}:{p_store:storeId});
    if(!live)return;
    if(error||!data||typeof data!=='object'||(owner&&!Array.isArray(data.rows))||(!owner&&!data.preview))throw Error('Consulta indisponível');
    setSnapshot({scope,data,at:Date.now()});setError(false);
   }catch{if(live)setError(true)}
   finally{active=false;if(live&&queued){queued=false;schedule()}}
  };
  const schedule=()=>{if(!live)return;clearTimeout(debounce);debounce=setTimeout(()=>void request(),350)};
  // Changes invalidate the server calculation, never derive money from event payload.
  try{
   channel=client.channel('flex-live-'+(storeId||'all')+'-'+crypto.randomUUID());
   for(const table of ['orders','deliveries'])channel=channel.on('postgres_changes',{event:'*',schema:'public',table,...(storeId?{filter:'store_id=eq.'+storeId}:{})},schedule);
   channel.subscribe(status=>{if(status==='SUBSCRIBED')schedule()});
  }catch{}
  const timer=setInterval(request,30000);
  const visible=()=>{if(document.visibilityState!=='hidden')schedule()};
  document.addEventListener('visibilitychange',visible);window.addEventListener('focus',visible);
  void request();
  return()=>{live=false;clearTimeout(debounce);clearInterval(timer);document.removeEventListener('visibilitychange',visible);window.removeEventListener('focus',visible);if(channel)void client.removeChannel(channel)};
 },[client,storeId,owner,page,scope,revision,externalRevision]);
 const current=snapshot?.scope===scope?snapshot:null;
 return {snapshot:current,error,refresh:()=>refresh(x=>x+1)};
}
function Amount({p}){return p?.commission_cents==null?'Em conciliação':money(p.commission_cents)}
function Gate({gate,notice}){if(typeof gate?.orders_blocked!=='boolean')return <span>Situação indisponível</span>;return <><span>{gate?.orders_blocked?'Pedidos bloqueados':'Pedidos liberados'}</span>{gate?.manual_blocked&&<small> · Suspensão administrativa</small>}{gate?.financial_blocked&&<small> · {statusLabel[notice?.notice_stage]||'Restrição comercial'}</small>}</>}
function Fresh({snapshot,error,refresh}){return <div className="line"><small>{error?'Falha na atualização; '+(snapshot?'último valor consultado pode estar desatualizado.':'valor indisponível.'):snapshot?'Atualizado '+date(snapshot.at)+' · eventos e consulta de segurança a cada 30s':'Consultando comissão…'}</small><button type="button" className="secondary" aria-label="Atualizar comissão" onClick={refresh}><RefreshCw size={15}/></button></div>}
const commissionRate=p=>(Number(p.commission_basis_points)/100).toLocaleString('pt-BR',{maximumFractionDigits:2})+'%';
export function FlexCommissionSummary({client,storeId,revision=0}){
 const {snapshot,error}=useAccrual(client,storeId,false,0,revision),p=snapshot?.data?.preview;
 if(!p||p.status==='unassigned'||Number(p.commission_basis_points)<=0)return null;
 return <article data-tone="purple" aria-label="Comissão Flex"><span className="store-stat-icon"><Receipt size={21}/></span><div><span>Comissão Flex</span><strong>{error?'Indisponível':<Amount p={p}/>}</strong><small>{error?'—':commissionRate(p)}</small></div></article>;
}
export function FlexCommissionLive({client,storeId}){
 const {snapshot,error,refresh}=useAccrual(client,storeId,false),r=snapshot?.data,p=r?.preview;
 if(p&&!error&&(p.status==='unassigned'||Number(p.commission_basis_points)<=0))return null;
 return <section className="sub-card" aria-label="Comissão Flex acumulada">
  <h3><Receipt size={19}/> Comissão Flex acumulada</h3>
  <p>Quarta-feira 00h00 a terça-feira 23h59 · vencimento quarta-feira · 48h de tolerância.</p>
  {p&&<><div className="line"><b>Comissão da semana</b><strong><Amount p={p}/></strong></div>
  <div className="line"><b>Base de produtos e complementos</b><span>{money(p.base_cents)}</span></div>
  <div className="line"><b>Taxa contratada</b><span>{commissionRate(p)}</span></div>
  <div className="line"><b>Pedidos elegíveis</b><span>{p.eligible_orders}</span></div>
  <div className="line"><b>Período</b><span>{day(p.period_start)} a {endDay(p.period_end_exclusive)}</span></div>
  <div className="line"><b>Vencimento</b><span>{date(p.due_at)}</span></div>
  <div className="line"><b>Situação de novos pedidos</b><Gate gate={r.gate} notice={r.notice}/></div>
  {p.unfinished_orders>0&&<p>{p.unfinished_orders} pedido(s) ainda em andamento.</p>}
  {p.unresolved_orders>0&&<p role="status">{p.unresolved_orders} pedido(s) em conciliação. Comissão final não confirmada.</p>}</>}
  <Fresh snapshot={snapshot} error={error} refresh={refresh}/>
  <small>Prévia da semana, não é fatura vencida. Taxas dos pedidos e recebimentos confirmados são valores separados.</small>
 </section>;
}
export function OwnerFlexAccrual({client,storeId=null,onStore,compact=false}){
 const [page,setPage]=useState(0),{snapshot,error,refresh}=useAccrual(client,storeId,true,page),p=snapshot?.data;
 return <section className="cc-card panel" aria-label="Comissão Flex em tempo real">
  <h3><Receipt size={19}/> Comissão Flex em tempo real</h3>
  {!compact&&<p>Apuração da semana atual por estabelecimento, separada de recebimentos e de faturas emitidas.</p>}
  {p&&<><div className="line"><b>Comissão acumulada na semana</b><strong style={compact?{fontSize:28}:undefined}>{p.total_cents==null?'Em conciliação':money(p.total_cents)}</strong></div>
  {compact&&<><div className="line"><span>Fechamento</span><b>Terça-feira, 23h59</b></div><div className="line"><span>Pagamento</span><b>Quarta-feira</b></div></>}
  <div className="line"><b>Total conhecido</b><span>{money(p.known_total_cents)} · {p.store_count} loja(s) Flex</span></div>
  {p.unresolved_stores>0&&<p role="status">{p.unresolved_stores} loja(s) com apuração pendente.</p>}
  {compact?<details><summary>Detalhamento por estabelecimento</summary>  <div style={{overflowX:'auto'}}><table><thead><tr><th>Estabelecimento</th><th>Base</th><th>Taxa</th><th>Comissão</th><th>Pedidos</th><th>Vencimento</th><th>Situação</th></tr></thead><tbody>{p.rows.map(r=><tr key={r.store_id}><td>{onStore?<button className="secondary" onClick={()=>onStore(r.store_id)}>{r.name}</button>:r.name}</td><td>{money(r.preview.base_cents)}</td><td>{commissionRate(r.preview)}</td><td><Amount p={r.preview}/></td><td>{r.preview.eligible_orders}</td><td>{date(r.preview.due_at)}</td><td><Gate gate={r.gate} notice={r.notice}/></td></tr>)}</tbody></table></div>
  {!p.rows.length&&<p>Nenhuma loja Flex vigente nesta seleção.</p>}
  <div className="line"><button className="secondary" disabled={page===0} onClick={()=>setPage(x=>x-1)}>Anterior</button><button className="secondary" disabled={!p.has_more} onClick={()=>setPage(x=>x+1)}>Próxima</button></div></details>:<>  <div style={{overflowX:'auto'}}><table><thead><tr><th>Estabelecimento</th><th>Base</th><th>Taxa</th><th>Comissão</th><th>Pedidos</th><th>Vencimento</th><th>Situação</th></tr></thead><tbody>{p.rows.map(r=><tr key={r.store_id}><td>{onStore?<button className="secondary" onClick={()=>onStore(r.store_id)}>{r.name}</button>:r.name}</td><td>{money(r.preview.base_cents)}</td><td>{commissionRate(r.preview)}</td><td><Amount p={r.preview}/></td><td>{r.preview.eligible_orders}</td><td>{date(r.preview.due_at)}</td><td><Gate gate={r.gate} notice={r.notice}/></td></tr>)}</tbody></table></div>
  {!p.rows.length&&<p>Nenhuma loja Flex vigente nesta seleção.</p>}
  <div className="line"><button className="secondary" disabled={page===0} onClick={()=>setPage(x=>x-1)}>Anterior</button><button className="secondary" disabled={!p.has_more} onClick={()=>setPage(x=>x+1)}>Próxima</button></div></>}
  </>}
  <Fresh snapshot={snapshot} error={error} refresh={refresh}/>
 </section>;
}
