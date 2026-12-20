import React,{useEffect,useRef,useState} from 'react';
import {Plug,Search,RefreshCw,ArrowRight,ShieldCheck} from 'lucide-react';
import IfoodConnections from './IfoodConnections.jsx';
import MarketplaceAccountsPanel from './MarketplaceAccountsPanel.jsx';
import {integrationCatalog} from './integrationCatalog.mjs';
import {merchantIntegrationCatalog,merchantHubProviderVisible,merchant99FoodSummary} from './integrationAvailability.mjs';
import MerchantLalamoveSetup from './MerchantLalamoveSetup.jsx';
import MerchantUberSetup from './MerchantUberSetup.jsx';
import MerchantMercadoPagoSetup from './MerchantMercadoPagoSetup.jsx';
import {validMpStatus} from './mercadoPagoOAuthBrowser.mjs';
import MerchantDeliveryRecoverySettings from './MerchantDeliveryRecoverySettings.jsx';
import './merchant-integration-hub.css';

const labels={available:'Disponível para conectar',active:'Ativa',connected:'Conectada',attention:'Precisa de atenção',paused:'Pausada',pending:'Aguardando autorização',unknown:'Status não verificado',unpublished:'Não publicado',sandbox:'Ambiente de teste',productionPilot:'Produção controlada'};
const categories=['Todos','Marketplaces','Logística','Pagamentos','Comunicação'];
const capabilityLabels={'payment.pix_online':'Pix online','payment.card_online':'Cartão online','delivery.quote':'Cotação de entrega','delivery.dispatch':'Solicitação de entregador','delivery.track':'Acompanhamento','delivery.cancel':'Cancelamento de entrega','marketplace.orders':'Sincronização de pedidos','communication.messages':'Mensagens'};
const normalize=s=>String(s).normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
export default function MerchantIntegrationHub({client,storeId,storeName,manager,menu,onMenu,onOrders}){
 const [activation,setActivation]=useState(''),[activationBusy,setActivationBusy]=useState(false);
 const [capabilities,setCapabilities]=useState([]),[rows,setRows]=useState([]),[ifood,setIfood]=useState('unknown'),[query,setQuery]=useState(''),[category,setCategory]=useState('Todos'),[selected,setSelected]=useState(''),[loading,setLoading]=useState(false),[error,setError]=useState(false);
 const generation=useRef(0),detail=useRef(null),refreshRef=useRef(null);
 const [recoveryOpen,setRecoveryOpen]=useState(false),[mpPilot,setMpPilot]=useState(null),[configVisible,setConfigVisible]=useState([]),[food99,setFood99]=useState(null);
 const dialogOpen=!!selected||recoveryOpen;
 function closeDialog(){setSelected('');setRecoveryOpen(false);setActivation('')}
 useEffect(()=>{
  if(!dialogOpen)return;
  const el=detail.current;
  if(!el)return;
  const opener=document.activeElement;
  if(!el.open)el.showModal();
  return()=>{if(el.open)el.close();if(opener instanceof HTMLElement&&opener.isConnected)opener.focus({preventScroll:true})};
 },[dialogOpen,selected,recoveryOpen]);
 useEffect(()=>{
  let live=true,running=false;
  const refresh=async()=>{
   if(!manager||!live||running)return;
   running=true;const seq=++generation.current;setLoading(true);
   try{
    const [links,release,requests,catalog,available,mp,visibility,mpProduction,foodAccounts,foodReview]=await Promise.all([
     client.rpc('pitacco_ifood_connections',{p_store:storeId}),
     client.rpc('pitacco_ifood_linking_status'),
     client.rpc('pitacco_ifood_central_requests',{p_store:storeId}),
     client.rpc('pitacco_merchant_integration_catalog',{p_store:storeId}),
     client.rpc('pitacco_merchant_integration_capabilities',{p_store:storeId}),
     window.location.origin==='https://app.pitacco.com.br'?client.functions.invoke('integration-mercado-pago-store-oauth',{body:{action:'status',store_id:storeId}}).catch(()=>null):Promise.resolve(null),
     Promise.resolve(client.rpc('pitacco_merchant_integration_visibility',{p_store:storeId})).catch(()=>null),
     window.location.origin==='https://app.pitacco.com.br'?client.functions.invoke('integration-mercado-pago-production-oauth',{body:{action:'status',store_id:storeId}}).catch(()=>null):Promise.resolve(null),
     Promise.resolve(client.rpc('pitacco_marketplace_accounts_v2',{p_store:storeId,p_provider:'99food'})).catch(()=>null),
     Promise.resolve(client.rpc('pitacco_merchant_99food_review_v2',{p_store:storeId})).catch(()=>null)
    ]);
    if(!live||seq!==generation.current)return;
    if(links.error||release.error||requests.error||!Array.isArray(links.data)||!Array.isArray(requests.data)||typeof release.data!=='boolean'){
     setIfood('unknown');setError(true);
    }else{
     const production=links.data.filter(r=>!r.test_only);
     setIfood(production.some(r=>r.enabled===true)?'active':production.length?'paused':requests.data.some(r=>['pending','awaiting'].includes(r.state))?'pending':release.data?'available':'paused');setError(false);
    }
    const published=!visibility?.error&&Array.isArray(visibility?.data)?visibility.data.filter(x=>typeof x==='string'):[];
    setConfigVisible(published.filter(merchantHubProviderVisible));
    setFood99(foodAccounts?.error||foodReview?.error?null:merchant99FoodSummary(foodAccounts?.data,foodReview?.data,storeId));
    setMpPilot(published.includes('mercado-pago')?(!mpProduction?.error&&validMpStatus(mpProduction?.data,'production')?'production':!mp?.error&&validMpStatus(mp?.data)?'sandbox':null):null);
    // Missing/unavailable registry means no new providers, not a fictional release.
    setRows(catalog.error?[]:merchantIntegrationCatalog(catalog.data).filter(r=>r.provider!=='ifood'&&merchantHubProviderVisible(r.provider)));
    setCapabilities(catalog.error||available.error||!Array.isArray(available.data)?[]:available.data.filter(x=>x&&Object.hasOwn(capabilityLabels,x.capability)).map(x=>({provider:x.provider,capability:x.capability})));
   }catch{if(live&&seq===generation.current){setRows([]);setCapabilities([]);setMpPilot(null);setConfigVisible([]);setFood99(null);setIfood('unknown');setError(true)}}
   finally{running=false;if(live&&seq===generation.current)setLoading(false)}
  };
  setRows([]);setCapabilities([]);setMpPilot(null);setConfigVisible([]);setFood99(null);setIfood('unknown');setSelected('');setRecoveryOpen(false);setQuery('');setCategory('Todos');setError(false);refreshRef.current=refresh;
  if(manager)void refresh();
  const timer=manager?setInterval(()=>{if(document.visibilityState==='visible')void refresh()},30000):null;
  const focus=()=>{if(document.visibilityState==='visible')void refresh()};
  if(manager){window.addEventListener('focus',focus);document.addEventListener('visibilitychange',focus)}
  return()=>{live=false;generation.current++;refreshRef.current=null;if(timer)clearInterval(timer);window.removeEventListener('focus',focus);document.removeEventListener('visibilitychange',focus)};
 },[client,storeId,manager]);
 if(!manager)return <section className="mih-shell" aria-label="Integrações da loja"><h2>Integrações</h2><p>Somente o gestor da loja pode configurar as conexões.</p></section>;
 const foodRegistry=rows.find(r=>r.provider==='99food');
 // Verified marketplace accounts are the authoritative status for the existing
 // 99Food runtime. The generic registry is used only to establish availability.
 const foodState=food99?.state==='empty'?(foodRegistry?.state==='available'||configVisible.includes('99food')?'available':'unknown'):food99?.state||'unknown';
 const foodCard={provider:'99food',state:foodState,...(food99?{accountCount:food99.total,activeAccounts:food99.active}:{})};
 const configCards=configVisible.filter(id=>merchantHubProviderVisible(id)&&!['ifood','99food'].includes(id)&&!rows.some(r=>r.provider===id)&&!(id==='mercado-pago'&&mpPilot)).map(provider=>({provider,state:'pending',informational:true}));
 const list=[{provider:'ifood',state:ifood},foodCard,...rows.filter(r=>merchantHubProviderVisible(r.provider)&&r.provider!=='99food'&&(!mpPilot||r.provider!=='mercado-pago')),...configCards].flatMap(r=>{const p=integrationCatalog.find(p=>p.id===r.provider);return p?[{...p,state:r.state,revision:r.revision,enabled:r.enabled,informational:r.informational===true,accountCount:r.accountCount,activeAccounts:r.activeAccounts}]:[]});
 if(mpPilot)list.push({...integrationCatalog.find(p=>p.id==='mercado-pago'),state:mpPilot==='production'?'productionPilot':'sandbox'});
 list.push({id:'proprio',name:'Cardápio digital',group:'Marketplaces',mark:'P',color:'#dc681b',description:'Canal próprio de vendas da loja.',state:menu==null?'unknown':menu.enabled?'active':'unpublished'});
 const visible=list.filter(p=>(category==='Todos'||p.group===category)&&normalize(p.name+' '+p.description).includes(normalize(query.trim())));
 const current=list.find(p=>p.id===selected);
 const currentCapabilities=current?.state==='active'?capabilities.filter(c=>c.provider===current.id):[];
 async function activate(){
  if(activationBusy||!current||!Number.isSafeInteger(current.revision)||!['connected','active','paused','attention'].includes(current.state))return;
  const enabling=!current.enabled;if(enabling&&current.state!=='connected')return;
  if(!window.confirm(enabling?'Ativar esta conexão verificada? Nenhuma contratação será feita automaticamente.':'Pausar novas operações deste parceiro?'))return;
  setActivationBusy(true);setActivation('');try{const r=await client.rpc('pitacco_merchant_integration_activate',{p_store:storeId,p_provider:current.id,p_enabled:enabling,p_revision:current.revision});if(r.error||r.data?.store_enabled!==enabling)throw Error('unconfirmed');setActivation('Preferência registrada. Atualizando situação.');}catch{setActivation('Não foi possível confirmar. Atualize antes de tentar novamente.')}finally{setActivationBusy(false);void refreshRef.current?.()}
 }
 function open(id){setActivation('');setRecoveryOpen(false);setSelected(id)}
 return <section className="mih-shell" aria-label="Integrações da loja">
  <header className="mih-hero"><div><span className="mih-kicker"><Plug size={16}/> CENTRAL DE INTEGRAÇÕES</span><h2>Conecte sua loja.</h2><p>Gerencie os parceiros disponíveis para {storeName||'seu estabelecimento'}, no seu ritmo.</p></div><button type="button" className="secondary" disabled={loading} onClick={()=>void refreshRef.current?.()}><RefreshCw size={16}/>{loading?'Consultando…':'Atualizar'}</button></header>
  <div className="mih-summary"><div><strong>{list.filter(p=>p.state==='active').length}</strong><span>Integrações ativas</span></div><div><strong>{list.filter(p=>p.state==='available').length}</strong><span>Disponíveis</span></div><div><strong>{list.filter(p=>['pending','attention','paused','unknown'].includes(p.state)).length}</strong><span>Acompanhar</span></div></div>
  {error&&<p role="status">Não foi possível confirmar todos os vínculos. Tente atualizar; nenhuma conexão foi alterada.</p>}
  <label className="mih-search"><Search size={18}/><input type="search" aria-label="Buscar integração da loja" placeholder="Buscar parceiro..." value={query} onChange={e=>setQuery(e.target.value)}/></label>
  <div className="mih-filter" aria-label="Categorias de integração">{categories.map(c=><button type="button" key={c} aria-pressed={category===c} onClick={()=>{setCategory(c);setSelected('')}}>{c}</button>)}</div>
  {visible.length===0&&<p>Nenhuma integração disponível nesta categoria ou busca.</p>}
  <div className="mih-grid">{visible.map(p=><button type="button" key={p.id} className="mih-provider" aria-haspopup="dialog" aria-expanded={p.id===selected} onClick={()=>open(p.id)}><span className="mih-mark" style={{background:p.color}}>{p.mark}</span><strong>{p.name}</strong><small>{p.description}</small><span className={'mih-state '+(p.state==='active'?'mih-active':'')}>{labels[p.state]||labels.unknown}</span>{p.id==='99food'&&Number.isInteger(p.accountCount)&&<small className="mih-account-count">{p.activeAccounts} {p.activeAccounts===1?'conta ativa':'contas ativas'} · {p.accountCount}/3 cadastradas</small>}<span className="mih-action">{p.informational?'Ver situação':p.state==='available'?'Conectar':'Gerenciar'}<ArrowRight size={15}/></span></button>)}</div>
  {dialogOpen&&<dialog ref={detail} className="mih-detail mih-config-dialog" aria-label={recoveryOpen?'Configurar entregas sob demanda':'Configurar '+(current?.name||'integração')} onCancel={e=>{e.preventDefault();closeDialog()}}><div className="mih-detail-heading">{current&&<span className="mih-mark" style={{background:current.color}}>{current.mark}</span>}<h3>{recoveryOpen?'Entregas sob demanda':current?.name||'Integração'}</h3><button type="button" className="secondary" autoFocus onClick={closeDialog}>Fechar</button></div><div className="mih-config-body">{recoveryOpen?<MerchantDeliveryRecoverySettings key={storeId} client={client} storeId={storeId}/>:!current?<p role="status">Esta integração não está mais disponível para a loja.</p>:current.id==='ifood'?<><IfoodConnections key={storeId} client={client} storeId={storeId} canRead={manager}/><MarketplaceAccountsPanel key={storeId+':ifood'} client={client} storeId={storeId} provider="ifood" manager={manager}/></>:current.id==='proprio'?<><p>Configure a publicação e as formas de atendimento e pagamento do seu cardápio.</p><button type="button" onClick={()=>{closeDialog();onMenu?.()}}>Configurar cardápio e pagamentos</button></>:current.id==='mercado-pago'&&mpPilot?<MerchantMercadoPagoSetup key={storeId+':'+mpPilot} client={client} storeId={storeId} environment={mpPilot}/>:current.id==='99food'?<><MarketplaceAccountsPanel key={storeId+':99food'} client={client} storeId={storeId} provider="99food" manager={manager}/><p>Novas autorizações dependem da liberação oficial no Control Center.</p></>:current.informational?<p>Configuração disponibilizada conforme liberação do Control Center. A conexão comercial depende da homologação e da autorização oficial; nenhuma operação real está liberada por este card.</p>:<>{Number.isSafeInteger(current.revision)&&(current.enabled||current.state==='connected')&&<button type="button" disabled={activationBusy||loading} onClick={()=>void activate()}>{current.enabled?'Pausar novas operações':'Ativar conexão verificada'}</button>}{activation&&<p role="status">{activation}</p>}{current.id==='lalamove'?<MerchantLalamoveSetup key={storeId} client={client} storeId={storeId} onChanged={()=>void refreshRef.current?.()}/>:current.id==='uber-direct'?<MerchantUberSetup key={storeId} client={client} storeId={storeId} onChanged={()=>void refreshRef.current?.()}/>:<p>O serviço foi informado pelo servidor. O assistente específico ainda precisa ser disponibilizado; não envie credenciais fora do fluxo oficial.</p>}{currentCapabilities.length>0&&<section aria-label="Capacidades verificadas da conexão"><h4>Recursos autorizados nesta loja</h4><ul>{currentCapabilities.map(c=><li key={c.capability}>{capabilityLabels[c.capability]}</li>)}</ul><p>As áreas de operação precisam utilizar esta mesma autorização antes de iniciar novas transações.</p></section>}</>}</div></dialog>}
  {(category==='Todos'||category==='Logística')&&<button type="button" className="secondary mih-recovery-button" aria-haspopup="dialog" onClick={()=>{setSelected('');setRecoveryOpen(true)}}>Configurar entregas sob demanda <ArrowRight size={15}/></button>}
  {(category==='Todos'||category==='Logística')&&<div className="mih-security"><div><strong>Despache a partir do pedido.</strong><p>Os entregadores próprios continuam com prioridade. Use Selecionar entregador no card do pedido para cotar e solicitar um parceiro liberado.</p></div>{onOrders&&<button type="button" className="secondary" onClick={onOrders}>Ir para Pedidos</button>}</div>}
  <footer className="mih-security"><ShieldCheck size={20}/><div><strong>Você decide quais serviços utilizar.</strong><p>Novos serviços só podem ser conectados após a liberação oficial. Os marketplaces pendentes são apenas informativos. Suas conexões não ativam outras lojas.</p></div></footer>
 </section>
}
