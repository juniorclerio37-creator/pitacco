import React,{useEffect,useState,useRef} from 'react';
import {Search,ArrowUpRight,Store,Filter,ChevronLeft,ChevronRight,ChevronDown,ChevronUp,RefreshCw,ShoppingBag,Layers,CreditCard,Activity,CalendarDays,CheckCircle2,Users,Plug,MoreHorizontal,Copy,LockKeyhole,Pencil,ClipboardList,X,MapPin,Receipt} from 'lucide-react';
import {count,controlStatus,commercialPlanLabel} from './controlCenter.mjs';
const date=v=>v?new Date(v).toLocaleDateString('pt-BR',{timeZone:'America/Sao_Paulo'}):'—';
const gate=r=>typeof r.orders_blocked!=='boolean'?'Não consultado':r.orders_blocked?(r.manual_blocked?'Bloqueio manual':'Bloqueio financeiro'):'Liberados';
const statusOptions=[['all','Todas as situações'],['active','Ativas'],['online','Abertas agora'],['offline','Fechadas agora'],['trial','Em teste'],['courtesy','Cortesia'],['suspended','Suspensas'],['overdue','Inadimplentes'],['legacy','Cadastro anterior']];
function Metric({icon:Icon,label,value,tone=''}){return <div className={'cc-directory-metric '+tone}><Icon size={19}/><span><small>{label}</small><strong>{value}</strong></span></div>}
function Quick({icon:Icon,label,onClick,ariaLabel}){return <button type="button" className="secondary cc-directory-quick" aria-label={ariaLabel||label} onClick={onClick}><Icon size={21}/><span>{label}</span></button>}
export default function ControlDirectory({client,stores=[],onOpen,onSection,onCopy,onBlocking,initialStatus='all',initialPlan='all',owner=false}){
 const [draft,setDraft]=useState(''),[query,setQuery]=useState(''),[status,setStatus]=useState(initialStatus||'all'),[plan,setPlan]=useState(initialPlan||'all'),[sort,setSort]=useState('name'),[page,setPage]=useState(0),[result,setResult]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false),[revision,retry]=useState(0);
 const [expanded,setExpanded]=useState(null),[more,setMore]=useState(null),[filters,setFilters]=useState(false),[metrics,setMetrics]=useState({});
 const dialog=useRef(null);
 useEffect(()=>{let live=true;setBusy(true);setResult(null);setMetrics({});setExpanded(null);setMore(null);(async()=>{try{const r=await client.rpc('pitacco_control_stores',{p_search:query,p_status:status,p_plan:plan,p_sort:sort,p_page:page});if(r.error||!Array.isArray(r.data?.rows))throw r.error||Error('A busca avançada não respondeu.');if(live){setResult(r.data);setError('')}}catch(e){if(live){setError(e.message||'Não foi possível consultar as lojas.');const fallback=stores.filter(s=>(!query||s.name.toLocaleLowerCase('pt-BR').includes(query.toLocaleLowerCase('pt-BR')))&&status==='all'&&plan==='all');setResult({rows:fallback.slice(page*20,page*20+20),total:fallback.length,page_size:20,fallback:true})}}finally{if(live)setBusy(false)}})();return()=>{live=false}},[client,query,status,plan,sort,page,revision]);
 useEffect(()=>{let live=true;const ids=result?.fallback?[]:result?.rows?.map(r=>r.id)||[];if(owner&&ids.length)client.rpc('pitacco_control_directory_metrics',{p_stores:ids}).then(({data,error})=>{if(live&&!error&&Array.isArray(data))setMetrics(Object.fromEntries(data.map(r=>[r.store_id,r])))}).catch(()=>{});return()=>{live=false}},[client,result,owner]);
 useEffect(()=>{const el=dialog.current;if(more&&el&&!el.open)el.showModal();else if(!more&&el?.open)el.close()},[more]);
 const current=result?.rows?.find(r=>r.id===more);
 const open=(row,section)=>{setMore(null);onSection?.(row,section)};
 return <section className="cc-directory cc-directory-modern" aria-label="Central de estabelecimentos">
  <div className="cc-dashboard-heading"><div><span className="cc-kicker">Gestão comercial</span><h1>Estabelecimentos</h1><p>Gerencie todas as lojas da sua operação Pitacco.</p></div><span className="cc-total-chip"><Store size={17}/>{result?count(result.total):'—'} estabelecimentos</span></div>
  <form className="cc-directory-search" onSubmit={e=>{e.preventDefault();setQuery(draft.trim());setPage(0)}}>
   <label className="cc-search-field"><Search size={19}/><input type="search" aria-label="Buscar estabelecimento por nome, CPF, CNPJ ou ID" placeholder="Buscar estabelecimentos" value={draft} onChange={e=>{setDraft(e.target.value);if(!e.target.value){setQuery('');setPage(0)}}}/></label>
   <button type="submit" disabled={busy} aria-label="Buscar estabelecimentos"><Search size={18}/><span>Buscar</span></button>
   <button type="button" className="secondary" aria-expanded={filters} onClick={()=>setFilters(v=>!v)}><Filter size={18}/><span>Filtros</span></button>
   <button className="secondary cc-icon" type="button" disabled={busy} aria-label="Atualizar estabelecimentos" onClick={()=>retry(n=>n+1)}><RefreshCw size={18}/></button>
  </form>
  {filters&&<div className="cc-directory-filter-grid cc-card">
   <label>Situação<select value={status} onChange={e=>{setStatus(e.target.value);setPage(0)}}>{statusOptions.map(([id,label])=><option key={id} value={id}>{label}</option>)}</select></label>
   <label>Plano<select value={plan} onChange={e=>{setPlan(e.target.value);setPage(0)}}><option value="all">Todos os planos</option><option value="free">Completo Flex</option><option value="complete">Completo Fixo</option></select></label>
   <label>Ordenação<select value={sort} onChange={e=>{setSort(e.target.value);setPage(0)}}><option value="name">Nome A–Z</option><option value="newest">Mais recentes</option><option value="oldest">Mais antigos</option></select></label>
  </div>}
  <div className="cc-directory-toolbar"><div className="cc-directory-pills" aria-label="Filtros rápidos">{[['all','Todos'],['active','Ativas'],['trial','Em teste'],['overdue','Inadimplentes'],['suspended','Suspensas']].map(([id,label])=><button key={id} type="button" className="secondary" aria-pressed={status===id} onClick={()=>{setStatus(id);setPage(0)}}>{label}</button>)}</div><label>Ordenar por<select aria-label="Ordenar estabelecimentos" value={sort} onChange={e=>{setSort(e.target.value);setPage(0)}}><option value="name">Nome A–Z</option><option value="newest">Mais recentes</option><option value="oldest">Mais antigos</option></select></label></div>
  {error&&<p className="cc-notice" role="alert">{error} {result?.fallback?'Exibindo apenas dados da consulta anterior.':''}</p>}
  <div className="cc-directory-list" role="region" aria-label="Estabelecimentos" aria-busy={busy}>
   {busy&&<p role="status">Consultando estabelecimentos…</p>}
   {result?.rows.map(r=>{const isOpen=expanded===r.id,m=metrics[r.id]||{};return <article key={r.id} className={'cc-card cc-directory-store'+(isOpen?' is-expanded':'')}>
    <div className="cc-directory-store-head">
     <button type="button" className="cc-directory-store-title" aria-expanded={isOpen} aria-label={'Expandir '+r.name} onClick={()=>setExpanded(isOpen?null:r.id)}><span className="cc-store-avatar">{r.name.slice(0,2).toLocaleUpperCase('pt-BR')}</span><span><strong>{r.name}</strong><small><MapPin size={13}/>{[r.city,r.state].filter(Boolean).join(' · ')||'Localização não informada'}{r.document_masked?' · '+r.document_masked:''}</small></span></button>
     <span className={'cc-badge cc-status-'+r.status}>{controlStatus[r.status]||'Consultar ficha'}</span>
     <button type="button" className="secondary cc-icon" aria-label={(isOpen?'Recolher ':'Expandir detalhes de ')+r.name} aria-expanded={isOpen} onClick={()=>setExpanded(isOpen?null:r.id)}>{isOpen?<ChevronUp size={20}/>:<ChevronDown size={20}/>}</button>
    </div>
    <div className="cc-directory-metrics">
     <Metric icon={ShoppingBag} label="Pedidos hoje" value={m.orders_today==null?'—':count(m.orders_today)}/>
     <Metric icon={Layers} label="Plano" value={commercialPlanLabel(r.plan)}/>
     <Metric icon={CreditCard} label="Novos pedidos" value={gate(r)} tone={r.orders_blocked===false?'is-ok':r.orders_blocked===true?'is-alert':''}/>
     <Metric icon={Activity} label="Cardápio" value={typeof r.online==='boolean'?(r.online?'Aberto':'Fechado'):'Não consultado'}/>
    </div>
    {isOpen&&<div className="cc-directory-expanded">
     <div className="cc-directory-facts"><Metric icon={CalendarDays} label="Cadastro desde" value={date(r.created_at)}/><Metric icon={CheckCircle2} label="Cadastro" value={typeof r.registration_complete==='boolean'?(r.registration_complete?'Preenchido':'A completar'):'Não consultado'}/><Metric icon={CalendarDays} label="Próxima cobrança" value={date(m.due_at)}/><Metric icon={Users} label="Equipe" value={r.users==null?'—':count(r.users)}/></div>
     <h3>Ações rápidas da loja</h3><div className="cc-directory-quick-grid">
      <Quick icon={ArrowUpRight} label="Abrir" ariaLabel={'Abrir '+r.name} onClick={()=>onOpen(r)}/>
      {owner&&<><Quick icon={CreditCard} label="Assinatura" onClick={()=>open(r,'Assinatura e pagamentos')}/><Quick icon={Receipt} label="Cobranças" onClick={()=>open(r,'Financeiro')}/><Quick icon={Plug} label="Integrações" onClick={()=>open(r,'Integrações')}/><Quick icon={Users} label="Equipe" onClick={()=>open(r,'Usuários e permissões')}/><Quick icon={MoreHorizontal} label="Mais ações" ariaLabel={'Mais ações de '+r.name} onClick={()=>setMore(r.id)}/></>}
     </div>
    </div>}
   </article>})}
   {!busy&&!result?.rows.length&&<div className="cc-empty"><Store size={32}/><h3>Nenhum estabelecimento encontrado</h3><p>Ajuste os filtros ou tente outra identificação.</p></div>}
  </div>
  <div className="cc-pagination"><span>{result?count(result.total):'—'} registros · página {page+1}{result?.total?' de '+Math.max(1,Math.ceil(result.total/20)):''}</span><div><button className="secondary" disabled={busy||page===0} onClick={()=>setPage(n=>n-1)}><ChevronLeft size={16}/> Anterior</button><button className="secondary" disabled={busy||!result||(page+1)*20>=result.total} onClick={()=>setPage(n=>n+1)}>Próxima <ChevronRight size={16}/></button></div></div>
  <p className="cc-source">CPF e CNPJ são pesquisados por correspondência exata. Apenas os últimos dígitos são exibidos.</p>
  <dialog ref={dialog} className="cc-directory-sheet" aria-label="Mais ações" onClose={()=>setMore(null)} onClick={e=>{if(e.target===e.currentTarget)setMore(null)}}>
   {current&&<div className="cc-directory-sheet-inner"><div className="cc-directory-sheet-heading"><div><h2>Mais ações</h2><small>{current.name}</small></div><button type="button" className="secondary cc-icon" aria-label="Fechar mais ações" onClick={()=>setMore(null)}><X size={21}/></button></div>
   <div className="cc-directory-more-grid">
    {onCopy&&<><Quick icon={Copy} label="Duplicar loja" ariaLabel={'Duplicar loja '+current.name} onClick={()=>{setMore(null);onCopy(current,'duplicate')}}/><Quick icon={Copy} label="Duplicar cardápio" ariaLabel={'Duplicar cardápio '+current.name} onClick={()=>{setMore(null);onCopy(current,'catalog')}}/></>}
    {onBlocking&&<Quick icon={LockKeyhole} label="Bloqueio e liberação" onClick={()=>{setMore(null);onBlocking(current)}}/>}
    <Quick icon={Pencil} label="Editar cadastro" onClick={()=>open(current,'Identidade')}/><Quick icon={ClipboardList} label="Ver auditoria" onClick={()=>open(current,'Histórico e auditoria')}/>
   </div></div>}
  </dialog>
 </section>;
}
