import React,{useEffect,useRef,useState} from 'react';
import {Search,ArrowUpRight,ArrowRight,RefreshCw,Plug,ShieldCheck,FlaskConical,Info} from 'lucide-react';
import {integrationCatalog,integrationGroups,filterIntegrations} from './integrationCatalog.mjs';
import {integrationCardState} from './integrationSetupState.mjs';
import ControlIntegrationOnboarding from './ControlIntegrationOnboarding.jsx';
import ControlPartnerVault from './ControlPartnerVault.jsx';
import ControlPartnerInbox from './ControlPartnerInbox.jsx';
import Control99EntregaVault from './Control99EntregaVault.jsx';
import Control99EntregaInbox from './Control99EntregaInbox.jsx';
import ControlIntegrationRelease from './ControlIntegrationRelease.jsx';
import MerchantLalamoveSetup from './MerchantLalamoveSetup.jsx';
import MerchantUberSetup from './MerchantUberSetup.jsx';
import ControlDeliveryHomologation from './ControlDeliveryHomologation.jsx';
import './integration-hub.css';

export default function ControlIntegrationHub({client,children,stores=[]}){
 const [sandboxStore,setSandboxStore]=useState('');
 const [step,setStep]=useState('connect'),[statusFilter,setStatusFilter]=useState('all');
 const dialogRef=useRef(null),dialogBodyRef=useRef(null);
 const closeProvider=()=>{setSelected(null);setSandboxStore('')};
 const [query,setQuery]=useState(''),[group,setGroup]=useState('Todos'),[selected,setSelected]=useState(null);
 const [releaseRows,setReleaseRows]=useState([]),[vaultRows,setVaultRows]=useState({});
 const [linking,setLinking]=useState(null),[loading,setLoading]=useState(false),[error,setError]=useState(false),[refresh,setRefresh]=useState(0);
 useEffect(()=>{
  let alive=true;setLoading(true);setError(false);
  client.rpc('pitacco_ifood_linking_status').then(({data,error})=>{
   if(!alive)return;
   if(error||typeof data!=='boolean'){setLinking(null);setError(true);}else setLinking(data);
  }).catch(()=>{if(alive){setLinking(null);setError(true)}}).finally(()=>{if(alive)setLoading(false)});
  return()=>{alive=false};
 },[client,refresh]);
 useEffect(()=>{
  let alive=true;
  const run=async()=>{
   const rpc=async(name,params)=>{try{const r=await client.rpc(name,params);return r.error?null:r.data}catch{return null}};
   const [release,v99,uber,lala]=await Promise.all([rpc('pitacco_owner_integration_catalog'),rpc('pitacco_99entrega_vault_status'),rpc('pitacco_partner_vault_status',{p_provider:'uber-direct'}),rpc('pitacco_partner_vault_status',{p_provider:'lalamove'})]);
   if(!alive)return;
   setReleaseRows(Array.isArray(release)?release:[]);
   setVaultRows({'99entrega':v99,'uber-direct':uber,lalamove:lala});
  };
  void run();return()=>{alive=false};
 },[client,refresh]);
 const card=p=>integrationCardState(p,releaseRows.find(r=>r.provider===p.id),vaultRows[p.id],linking);
 const visible=filterIntegrations(query,group).filter(p=>statusFilter==='all'||(statusFilter==='released'?card(p).released:statusFilter==='pending'?card(p).tone==='warning':card(p).tone==='neutral'));
 const provider=integrationCatalog.find(p=>p.id===selected),current=provider?card(provider):null;
 const hasRelease=provider&&['99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp'].includes(provider.id);
 const steps=[['connect',current?.type==='merchant'?'1. Configuração':'1. Conectar'],['validate','2. Validar'],...(hasRelease?[['release','3. Liberar']]:[])];
 function openProvider(p){setSandboxStore('');setStep(card(p).tab);setSelected(p.id)}
 function changeStep(next){setStep(next);dialogBodyRef.current?.scrollTo({top:0})}
 const reloadSetup=()=>setRefresh(n=>n+1);
 const tools=React.Children.toArray(children);
 const selectedTool=provider?.target?tools.find(tool=>React.isValidElement(tool)&&tool.props.id===provider.target):null;
 const openTool=()=>changeStep('connect');
 useEffect(()=>{
  if(!selected)return;
  const dialog=dialogRef.current;
  if(!dialog)return;
  const opener=document.activeElement;
  if(!dialog.open)dialog.showModal();
  return()=>{if(dialog.open)dialog.close();if(opener instanceof HTMLElement&&opener.isConnected)opener.focus({preventScroll:true})};
 },[selected]);
 return <section className="ih-shell" aria-label="Central de integrações">
  <header className="ih-hero">
   <div><span className="ih-eyebrow"><Plug size={15}/> PITACCO INTEGRATION HUB</span><h1>Integrações</h1><p>Configure o Pitacco, homologue parceiros e libere os serviços para as lojas.</p></div>
   <button type="button" className="ih-refresh" disabled={loading} onClick={()=>setRefresh(n=>n+1)}><RefreshCw size={16}/>{loading?'Consultando…':'Atualizar situação'}</button>
  </header>
  <div className="ih-metrics">
   <article><Plug size={19}/><div><small>Serviços no catálogo</small><strong>{integrationCatalog.length}</strong></div></article>
   <article><ShieldCheck size={19}/><div><small>Liberações confirmadas</small><strong>{integrationCatalog.filter(p=>card(p).released).length}</strong></div></article>
   <article><FlaskConical size={19}/><div><small>Pendências verificadas</small><strong>{integrationCatalog.filter(p=>card(p).tone==='warning').length}</strong></div></article>
  </div>
  {error&&<p role="status" className="ih-info"><Info size={16}/> Não foi possível consultar a liberação do iFood. Nenhuma configuração foi alterada.</p>}
  <div className="ih-toolbar">
   <label className="ih-search"><Search size={18}/><input type="search" placeholder="Buscar integração..." aria-label="Buscar integração" value={query} onChange={e=>setQuery(e.target.value)}/></label>
   <div className="ih-filters" aria-label="Situação das integrações">{[['all','Todas'],['released','Liberadas'],['pending','Pendentes'],['unknown','Não verificadas']].map(([id,label])=><button key={id} type="button" aria-pressed={statusFilter===id} onClick={()=>setStatusFilter(id)}>{label}</button>)}</div>
   <div className="ih-filters" aria-label="Categorias">{['Todos',...integrationGroups].map(g=><button type="button" key={g} aria-pressed={g===group} onClick={()=>{setGroup(g);setSelected(null)}}>{g}</button>)}</div>
  </div>
  {visible.length===0&&<p role="status" className="ih-empty">Nenhum serviço encontrado. Altere a busca ou a categoria.</p>}
  {integrationGroups.map(g=>{
   const entries=visible.filter(p=>p.group===g);if(!entries.length)return null;
   return <section key={g} className="ih-category"><h2>{g}<span>{entries.length}</span></h2><div className="ih-grid">{entries.map(p=><button type="button" key={p.id} className="ih-provider" aria-haspopup="dialog" aria-expanded={p.id===selected} onClick={()=>openProvider(p)}>
    <div className="ih-provider-top"><span className="ih-mark" style={{background:p.color}}>{p.mark}</span><span className={'ih-status ih-status-pill ih-'+card(p).tone}><i/>{card(p).status}</span></div>
    <strong>{p.name}</strong><span className="ih-description">{p.description}</span>
    <span className="ih-account-model">{card(p).label}</span><span className="ih-card-action">{card(p).action}<ArrowRight size={16}/></span>
   </button>)}</div></section>
  })}
  {provider&&<dialog key={provider.id} ref={dialogRef} className="ih-detail ih-provider-dialog" aria-label={'Configurar '+provider.name} onCancel={e=>{e.preventDefault();closeProvider()}}>
   <div className="ih-detail-head"><span className="ih-mark" style={{background:provider.color}}>{provider.mark}</span><div><h2>{provider.name}</h2><p>{provider.scope}</p></div><button type="button" className="secondary" autoFocus onClick={closeProvider}>Fechar</button></div>
   <div className="ih-step-nav" aria-label="Etapas da integração">{steps.map(([id,label])=><button key={id} type="button" aria-pressed={step===id} onClick={()=>changeStep(id)}>{label}</button>)}</div>
   <div className="ih-dialog-body" ref={dialogBodyRef}>
    <div className="ih-model-note"><strong>{current.label}</strong><p>{current.detail}</p><span className={'ih-status ih-status-pill ih-'+current.tone}><i/>{current.status}</span></div>
    {step==='connect'&&<>
      {provider.id==='99entrega'&&<Control99EntregaVault client={client} onChanged={reloadSetup}/>}
      {current.type==='merchant'&&<p>As credenciais comerciais de cada estabelecimento são cadastradas no painel do lojista após a liberação. Use a etapa Validar para os testes do Pitacco.</p>}
      {selectedTool}
      {!selectedTool&&provider.id!=='99entrega'&&current.type!=='merchant'&&<p className="ih-info"><Info size={16}/> Ainda não há formulário específico de configuração neste cartão. Nenhuma credencial é solicitada aqui.</p>}
      {provider.docs&&<a className="ih-doclink" href={provider.docs} target="_blank" rel="noopener noreferrer">Onde encontrar as informações <ArrowUpRight size={15}/></a>}
      <div className="ih-detail-actions"><button type="button" onClick={()=>changeStep('validate')}>Continuar para validação <ArrowRight size={16}/></button></div>
    </>}
    {step==='validate'&&<>
      {['99entrega','uber-direct','lalamove'].includes(provider.id)&&<label className="ih-test-store">Loja de teste (opcional)<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
      <ControlDeliveryHomologation key={'preflight-'+provider.id} client={client} provider={provider.id} storeId={sandboxStore||null} onOpenIfood={()=>openTool(provider)}/>
      {!['99entrega','uber-direct','lalamove','ifood-shipping'].includes(provider.id)&&<p>Consulte os requisitos oficiais e registre as evidências na ferramenta de configuração disponível. A homologação não é aprovada automaticamente pelo catálogo.</p>}
      <details className="ih-advanced"><summary>Configurações avançadas · credenciais de teste e webhooks</summary>
       {provider.id==='99entrega'&&<><Control99EntregaVault client={client} onChanged={reloadSetup}/><Control99EntregaInbox client={client}/><p>O modelo de vínculo por estabelecimento está sujeito à confirmação da 99. As contas individuais existentes abaixo são apenas ferramentas de homologação.</p><section className="ih-webhook"><h4>Conta individual da 99Entrega</h4><label>Estabelecimento de homologação<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>{sandboxStore&&<Control99EntregaVault key={'99-'+sandboxStore} client={client} storeId={sandboxStore} onChanged={reloadSetup}/>} {sandboxStore&&<Control99EntregaInbox key={'99-webhook-'+sandboxStore} client={client} storeId={sandboxStore}/>}</section></>}
       {['uber-direct','lalamove'].includes(provider.id)&&<><ControlPartnerVault key={provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/><ControlPartnerInbox key={'inbox-'+provider.id} client={client} provider={provider.id}/><section className="ih-webhook" aria-label="Conta de estabelecimento para homologação"><h4>Conta de teste do estabelecimento</h4><p>Use uma conta sandbox própria. Antes da liberação comercial, somente o proprietário do Pitacco com segundo fator e vínculo de gestor da loja pode conectar a conta. Nenhum pedido será criado.</p><label>Estabelecimento de homologação<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>{sandboxStore&&(provider.id==='lalamove'?<MerchantLalamoveSetup key={'lala-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>:<MerchantUberSetup key={'uber-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>)}</section></>}
       <ControlIntegrationOnboarding key={provider.id} provider={provider.id}/>
      </details>
      {hasRelease&&<div className="ih-detail-actions"><button type="button" onClick={()=>changeStep('release')}>Ver liberação comercial <ArrowRight size={16}/></button></div>}
    </>}
    {step==='release'&&hasRelease&&<><ControlIntegrationRelease key={'release-'+provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/>{current.pending&&<p className="ih-info"><Info size={16}/> Confirme com a 99Entrega o vínculo individual e a responsabilidade financeira antes da liberação comercial.</p>}</>}
   </div>
  </dialog>}
 </section>;
}
