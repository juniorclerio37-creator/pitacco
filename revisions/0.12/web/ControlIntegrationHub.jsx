import React,{useEffect,useRef,useState} from 'react';
import {Search,ArrowUpRight,ArrowRight,RefreshCw,Plug,ShieldCheck,FlaskConical,Globe,Info} from 'lucide-react';
import {integrationCatalog,integrationGroups,filterIntegrations,integrationStatus} from './integrationCatalog.mjs';
import {connectorSetupState} from './integrationSetupState.mjs';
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
 const setup=p=>connectorSetupState(p,releaseRows.find(r=>r.provider===p.id),vaultRows[p.id]);
 const visible=filterIntegrations(query,group),provider=integrationCatalog.find(p=>p.id===selected);
 const reloadSetup=()=>setRefresh(n=>n+1);
 const tools=React.Children.toArray(children);
 const selectedTool=provider?.target?tools.find(tool=>React.isValidElement(tool)&&tool.props.id===provider.target):null;
 const openTool=p=>{const el=dialogBodyRef.current?.querySelector('[id="'+p.target+'"]');if(el){el.scrollIntoView({block:'start'});el.focus({preventScroll:true});}};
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
   <div><span className="ih-eyebrow"><Plug size={15}/> PITACCO INTEGRATION HUB</span><h1>Suas integrações, em um só lugar.</h1><p>Encontre os parceiros, acompanhe a situação e acesse as ferramentas de configuração e homologação existentes.</p></div>
   <button type="button" className="ih-refresh" disabled={loading} onClick={()=>setRefresh(n=>n+1)}><RefreshCw size={16}/>{loading?'Consultando…':'Atualizar situação'}</button>
  </header>
  <div className="ih-metrics">
   <article><Plug size={19}/><div><small>Serviços no catálogo</small><strong>{integrationCatalog.length}</strong></div></article>
   <article><ShieldCheck size={19}/><div><small>iFood · vínculo comercial</small><strong className="ih-word">{loading?'Consultando…':linking===true?'Liberado':linking===false?'Pausado':'Não verificado'}</strong></div></article>
   <article><FlaskConical size={19}/><div><small>Ferramentas existentes</small><strong>{integrationCatalog.filter(p=>p.target).length}</strong></div></article>
  </div>
  {error&&<p role="status" className="ih-info"><Info size={16}/> Não foi possível consultar a liberação do iFood. Nenhuma configuração foi alterada.</p>}
  <div className="ih-toolbar">
   <label className="ih-search"><Search size={18}/><input type="search" placeholder="Buscar integração..." aria-label="Buscar integração" value={query} onChange={e=>setQuery(e.target.value)}/></label>
   <div className="ih-filters" aria-label="Categorias">{['Todos',...integrationGroups].map(g=><button type="button" key={g} aria-pressed={g===group} onClick={()=>{setGroup(g);setSelected(null)}}>{g}</button>)}</div>
  </div>
  {visible.length===0&&<p role="status" className="ih-empty">Nenhum serviço encontrado. Altere a busca ou a categoria.</p>}
  {integrationGroups.map(g=>{
   const entries=visible.filter(p=>p.group===g);if(!entries.length)return null;
   return <section key={g} className="ih-category"><h2>{g}<span>{entries.length}</span></h2><div className="ih-grid">{entries.map(p=><button type="button" key={p.id} className="ih-provider" aria-haspopup="dialog" aria-expanded={p.id===selected} onClick={()=>{setSandboxStore('');setSelected(p.id)}}>
    <div className="ih-provider-top"><span className="ih-mark" style={{background:p.color}}>{p.mark}</span><ArrowRight size={18}/></div>
    <strong>{p.name}</strong><span className="ih-description">{p.description}</span>
    <span className={'ih-status '+(p.id==='ifood'&&linking===true||setup(p)?.tone==='success'?'ih-live':setup(p)?.tone==='warning'?'ih-warning':'')}><i/>{setup(p)?.label||integrationStatus(p,linking)}</span>{setup(p)&&<span className="ih-next">{setup(p).next}</span>}
   </button>)}</div></section>
  })}
  {provider&&<dialog key={provider.id} ref={dialogRef} className="ih-detail ih-provider-dialog" aria-label={'Configurar '+provider.name} onCancel={e=>{e.preventDefault();closeProvider()}}>
   <div className="ih-detail-head"><span className="ih-mark" style={{background:provider.color}}>{provider.mark}</span><div><h2>{provider.name}</h2><p>{provider.scope}</p></div><button type="button" className="secondary" autoFocus onClick={closeProvider}>Fechar</button></div>
   <div className="ih-dialog-body" ref={dialogBodyRef}>
   <div className="ih-environments"><article><FlaskConical size={20}/><div><strong>Teste / homologação</strong><p>{provider.target?'Acesse as ferramentas existentes e confira o ambiente indicado antes de executar.':'O conector precisa de implementação e validação no ambiente de teste.'}</p></div></article><article><Globe size={20}/><div><strong>Produção</strong><p>{provider.id==='ifood'?'A conexão existente não será modificada pelo catálogo.':'A situação comercial deve ser confirmada pelo conector; este catálogo não habilita serviços.'}</p></div></article></div>
   <div className="ih-detail-actions">{provider.target&&<button type="button" onClick={()=>openTool(provider)}>Abrir ferramentas existentes <ArrowRight size={16}/></button>}{provider.docs&&<a href={provider.docs} target="_blank" rel="noopener noreferrer">Documentação oficial <ArrowUpRight size={15}/></a>}</div>
   {provider.id==='99entrega'&&<><Control99EntregaVault client={client} onChanged={reloadSetup}/><Control99EntregaInbox client={client}/><section className="ih-webhook"><h4>Conta individual da 99Entrega</h4><label>Estabelecimento de homologação<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>{sandboxStore&&<Control99EntregaVault key={'99-'+sandboxStore} client={client} storeId={sandboxStore} onChanged={reloadSetup}/>} {sandboxStore&&<Control99EntregaInbox key={'99-webhook-'+sandboxStore} client={client} storeId={sandboxStore}/>}</section></>}
   {['uber-direct','lalamove'].includes(provider.id)&&<><ControlPartnerVault key={provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/><ControlPartnerInbox key={'inbox-'+provider.id} client={client} provider={provider.id}/></>}
   {!provider.target&&!['99entrega','uber-direct','lalamove'].includes(provider.id)&&<p className="ih-info"><Info size={16}/> Ainda não há ferramenta específica conectada a este cartão. Nenhuma credencial é solicitada nesta etapa.</p>}
   {['uber-direct','lalamove'].includes(provider.id)&&<section className="ih-webhook" aria-label="Conta de estabelecimento para homologação"><h4>Conta de teste do estabelecimento</h4><p>Use uma conta sandbox própria. Antes da liberação comercial, somente o proprietário do Pitacco com segundo fator e vínculo de gestor da loja pode conectar a conta. Nenhum pedido será criado.</p><label>Estabelecimento de homologação<select value={sandboxStore} onChange={e=>setSandboxStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>{sandboxStore&&(provider.id==='lalamove'?<MerchantLalamoveSetup key={'lala-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>:<MerchantUberSetup key={'uber-'+sandboxStore} client={client} storeId={sandboxStore} sandboxOnly onChanged={reloadSetup}/>)}</section>}
   {selectedTool}
   <ControlIntegrationOnboarding key={provider.id} provider={provider.id}/>
   <ControlDeliveryHomologation key={'preflight-'+provider.id} client={client} provider={provider.id} storeId={sandboxStore||null} onOpenIfood={()=>openTool(provider)}/>
   <ControlIntegrationRelease key={'release-'+provider.id} client={client} provider={provider.id} onChanged={reloadSetup}/>
   </div>
  </dialog>}
 </section>;
}
