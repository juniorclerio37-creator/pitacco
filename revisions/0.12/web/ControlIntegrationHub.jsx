import React,{useEffect,useRef,useState} from 'react';
import {Search,ArrowUpRight,ArrowRight,RefreshCw,Plug,ShieldCheck,FlaskConical,Info} from 'lucide-react';
import {integrationCatalog,integrationGroups,filterIntegrations} from './integrationCatalog.mjs';
import {integrationCardState} from './integrationSetupState.mjs';
import ControlIntegrationOnboarding from './ControlIntegrationOnboarding.jsx';
import ControlPartnerVault from './ControlPartnerVault.jsx';
import ControlMercadoPagoVault from './ControlMercadoPagoVault.jsx';
import ControlPartnerInbox from './ControlPartnerInbox.jsx';
import Control99EntregaVault from './Control99EntregaVault.jsx';
import Control99FoodSandbox from './Control99FoodSandbox.jsx';
import Control99EntregaInbox from './Control99EntregaInbox.jsx';
import ControlIntegrationRelease from './ControlIntegrationRelease.jsx';
import Control99FoodProductionStatus from './Control99FoodProductionStatus.jsx';
import ControlMarketplaceMonitor from './ControlMarketplaceMonitor.jsx';
import ControlIntegrationVisibility from './ControlIntegrationVisibility.jsx';
import MerchantLalamoveSetup from './MerchantLalamoveSetup.jsx';
import MerchantUberSetup from './MerchantUberSetup.jsx';
import ControlDeliveryHomologation from './ControlDeliveryHomologation.jsx';
import IfoodShippingTest from './IfoodShippingTest.jsx';
import IfoodConnections from './IfoodConnections.jsx';
import OwnerIfoodCentralRequests from './OwnerIfoodCentralRequests.jsx';
import Owner99FoodRequests from './Owner99FoodRequests.jsx';
import './integration-hub.css';

export default function ControlIntegrationHub({client,children,stores=[]}){
 const [sandboxStore,setSandboxStore]=useState('');
 const [pendingRequests,setPendingRequests]=useState({ifood:null,'99food':null});
 const [step,setStep]=useState('connect'),[statusFilter,setStatusFilter]=useState('all');
 const dialogRef=useRef(null),dialogBodyRef=useRef(null);
 const closeProvider=()=>{setSelected(null);setSandboxStore('')};
 const [query,setQuery]=useState(''),[group,setGroup]=useState('Todos'),[selected,setSelected]=useState(null);
 const [releaseRows,setReleaseRows]=useState([]),[vaultRows,setVaultRows]=useState({}),[food99Status,setFood99Status]=useState(null);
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
   const [release,v99,uber,lala,production99]=await Promise.all([rpc('pitacco_owner_integration_catalog'),rpc('pitacco_99entrega_vault_status'),rpc('pitacco_partner_vault_status',{p_provider:'uber-direct'}),rpc('pitacco_partner_vault_status',{p_provider:'lalamove'}),rpc('pitacco_owner_99food_production_status')]);
   if(!alive)return;
   setReleaseRows(Array.isArray(release)?release:[]);setFood99Status(production99);
   setVaultRows({'99entrega':v99,'uber-direct':uber,lalamove:lala});
  };
  void run();return()=>{alive=false};
 },[client,refresh]);
 useEffect(()=>{
  let live=true,running=false;
  async function load(){if(running)return;running=true;
   const count=async(name,predicate)=>{try{const r=await client.rpc(name);return !r.error&&Array.isArray(r.data)?r.data.filter(predicate).length:null}catch{return null}};
   try{const [ifood,food99]=await Promise.all([
    count('pitacco_owner_ifood_central_requests',r=>r.state==='pending'),
    count('pitacco_owner_99food_requests_v2',r=>r.state==='pending'&&(!r.review_state||r.review_state==='pending'))
   ]);if(live)setPendingRequests({ifood,'99food':food99})}finally{running=false}
  }
  void load();const timer=setInterval(load,15000);return()=>{live=false;clearInterval(timer)};
 },[client,refresh,selected]);
 const card=p=>integrationCardState(p,releaseRows.find(r=>r.provider===p.id),vaultRows[p.id],linking,food99Status);
 const visible=filterIntegrations(query,group).filter(p=>statusFilter==='all'||(statusFilter==='released'?card(p).released:statusFilter==='pending'?card(p).tone==='warning':card(p).tone==='neutral'));
 const provider=integrationCatalog.find(p=>p.id===selected),current=provider?card(provider):null;
 const hasRelease=provider&&['99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp'].includes(provider.id);
 const steps=[...(['ifood','99food'].includes(provider?.id)?[['requests','Solicitações']]:[]),['connect','Credenciais'],['webhook','Webhook'],['validate','Testes'],...(hasRelease?[['release','Liberação']]:[])];
 function openProvider(p){setSandboxStore('');setStep(['ifood','99food'].includes(p.id)?'requests':'connect');setSelected(p.id)}
 function changeStep(next){setStep(next);dialogBodyRef.current?.scrollTo({top:0})}
 const reloadSetup=()=>setRefresh(n=>n+1);
 const tools=React.Children.toArray(children);
 const tool=provider?.target?tools.find(tool=>React.isValidElement(tool)&&tool.props.id===provider.target):null;
 const selectedTool=provider?.target==='hub-general'&&tool?React.cloneElement(tool,{},React.Children.map(tool.props.children,child=>React.isValidElement(child)?React.cloneElement(child,{integrationId:provider.id}):child)):tool;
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
  <ControlMarketplaceMonitor client={client}/>
  <section className="ih-request-shortcuts" aria-label="Solicitações de lojas">
   {['ifood','99food'].map(id=><button type="button" key={id} className="secondary ih-request-shortcut" onClick={()=>openProvider(integrationCatalog.find(p=>p.id===id))}><span>{id==='ifood'?'iFood':'99Food'} · Solicitações</span><strong>{pendingRequests[id]===null?'Não consultado':pendingRequests[id]+' em análise'}</strong><ArrowRight size={16}/></button>)}
  </section>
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
    {step==='requests'&&provider.id==='ifood'&&<OwnerIfoodCentralRequests client={client}/>}
    {step==='requests'&&provider.id==='99food'&&<Owner99FoodRequests client={client} stores={stores}/>}
    {step==='connect'&&<>
      <h3>Credenciais e conexão</h3>
      {current.type==='merchant'&&provider.id!=='mercado-pago'&&<p>As credenciais comerciais pertencem a cada lojista e são cadastradas na conta dele. Abaixo, utilize somente as ferramentas de homologação da plataforma.</p>}
      {provider.id==='mercado-pago'&&<ControlMercadoPagoVault client={client} onChanged={reloadSetup}/>}
      {provider.id==='99entrega'&&<Control99EntregaVault client={client} onChanged={reloadSetup}/>}
      {['uber-direct','lalamove'].includes(provider.id)&&<ControlPartnerVault key={provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/>}
      {provider.id==='ifood-shipping'&&<section className="ih-webhook"><h4>Conta de homologação Shipping</h4><p>Utiliza a conta de teste iFood autorizada no servidor. Não altere a conexão Order/Events de produção. Selecione a loja na aba Testes e consulte a conexão e o aplicativo de teste.</p><button type="button" onClick={()=>changeStep('validate')}>Abrir homologação Shipping</button></section>}
      {provider.id==='ifood'&&<p className="ih-info"><Info size={16}/> A conexão Order/Events existente é preservada. O formulário de credenciais centrais não está ligado ao cofre por este painel; não substitua as chaves em uso.</p>}
      {provider.id==='99food'&&<><Control99FoodProductionStatus data={food99Status} onRefresh={reloadSetup} onRequests={()=>changeStep('requests')}/><details className="ih-advanced"><summary>Credenciais de homologação (sandbox)</summary><Control99FoodSandbox client={client} onChanged={reloadSetup}/></details></>}
      {!['99entrega','uber-direct','lalamove','mercado-pago'].includes(provider.id)&&!['hub-ifood','hub-99food'].includes(provider.target)&&<p className="ih-info"><Info size={16}/> {current.type==='merchant'?'O cadastro de produção é individual, pelo lojista.':'O formulário de credenciais centrais ainda não está conectado a uma operação segura nesta interface. As configurações já existentes no servidor permanecem intactas.'}</p>}
      {['99entrega','uber-direct','lalamove'].includes(provider.id)&&<><label className="ih-test-store">Estabelecimento de teste (opcional)<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>{sandboxStore&&<section className="ih-webhook"><h4>Conta individual de homologação</h4><p>Somente credenciais de teste, sem ativar entregas comerciais.</p>{provider.id==='99entrega'?<Control99EntregaVault key={'99-'+sandboxStore} client={client} storeId={sandboxStore} onChanged={reloadSetup}/>:provider.id==='lalamove'?<MerchantLalamoveSetup key={'lala-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>:<MerchantUberSetup key={'uber-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>}</section>}</>}
      {provider.docs&&<a className="ih-doclink" href={provider.docs} target="_blank" rel="noopener noreferrer">Onde encontrar as credenciais <ArrowUpRight size={15}/></a>}
      <div className="ih-detail-actions"><button type="button" onClick={()=>changeStep('webhook')}>Ver webhook <ArrowRight size={16}/></button></div>
    </>}
    {step==='webhook'&&<>
      <ControlIntegrationOnboarding key={provider.id} provider={provider.id} webhookOnly/>
      {provider.id==='99entrega'&&<><Control99EntregaInbox client={client}/>{sandboxStore&&<Control99EntregaInbox key={'99-webhook-'+sandboxStore} client={client} storeId={sandboxStore}/>}</>}
      {['uber-direct','lalamove'].includes(provider.id)&&<><p>O endereço geral é um receptor de homologação. O webhook individual é preparado na conexão da conta de teste e, em produção, depende da autorização do lojista.</p><ControlPartnerInbox key={'inbox-'+provider.id} client={client} provider={provider.id}/><button type="button" className="secondary" onClick={()=>changeStep('connect')}>Abrir configuração da conta de teste</button></>}
      <div className="ih-detail-actions"><button type="button" onClick={()=>changeStep('validate')}>Continuar para testes <ArrowRight size={16}/></button></div>
    </>}
    {step==='validate'&&<>
      {['99entrega','uber-direct','lalamove','ifood-shipping'].includes(provider.id)&&<label className="ih-test-store">{provider.id==='ifood-shipping'?'Loja de homologação Shipping':'Loja de teste (opcional)'}<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
      {provider.id!=='ifood-shipping'&&<ControlDeliveryHomologation key={'preflight-'+provider.id} client={client} provider={provider.id} storeId={sandboxStore||null}/>}
      {provider.id==='ifood-shipping'?<section id="hub-ifood-shipping" className="ih-tool" aria-label="Testes específicos Shipping">{sandboxStore?<React.Fragment key={sandboxStore}><IfoodShippingTest client={client} store={sandboxStore}/><details className="ih-advanced"><summary>Vínculo da loja de teste</summary><IfoodConnections client={client} storeId={sandboxStore} canRead test/></details></React.Fragment>:<div className="ih-webhook"><h3>Comece a homologação Shipping</h3><p>Selecione a loja de homologação acima. Os cinco cenários oficiais serão exibidos diretamente, sem navegar pela homologação Order/Events.</p></div>}<p>Use somente pedidos e endereços do ambiente de teste. O aceite de uma solicitação não significa conclusão da entrega ou aprovação oficial.</p><a href="https://developer.ifood.com.br/pt-BR/" target="_blank" rel="noopener noreferrer">Abrir Portal do Desenvolvedor iFood</a></section>:selectedTool}
      {!selectedTool&&!['99entrega','uber-direct','lalamove','ifood-shipping'].includes(provider.id)&&<p>O roteiro de homologação depende dos requisitos oficiais deste serviço.</p>}
      <details className="ih-advanced"><summary>Orientações do fornecedor</summary><ControlIntegrationOnboarding key={provider.id} provider={provider.id}/></details>
      {hasRelease&&provider.id!=='ifood-shipping'&&<div className="ih-detail-actions"><button type="button" onClick={()=>changeStep('release')}>Ver liberação comercial <ArrowRight size={16}/></button></div>}
    </>}
    {step==='release'&&hasRelease&&<><ControlIntegrationVisibility key={'visibility-'+provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/>{provider.id==='99food'?<Control99FoodProductionStatus data={food99Status} onRefresh={reloadSetup} onRequests={()=>changeStep('requests')}/>:<ControlIntegrationRelease key={'release-'+provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/>}{current.pending&&<p className="ih-info"><Info size={16}/> Confirme com a 99Entrega o vínculo individual e a responsabilidade financeira antes da liberação comercial.</p>}</>}
   </div>
  </dialog>}
 </section>;
}
