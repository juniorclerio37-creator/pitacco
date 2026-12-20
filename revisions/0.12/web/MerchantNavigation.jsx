import React,{useEffect,useRef,useState} from 'react';
import {createPortal} from 'react-dom';
import {LayoutDashboard,ShoppingBag,Utensils,Bike,Users,Gift,Wallet,Plug,Settings,Headphones,Lightbulb,ChevronDown,ChevronRight,ChevronsUpDown,PanelLeftClose,PanelLeftOpen,Search,Star,Store,Menu,LogOut,UserCircle,Sun,Moon,RefreshCw,Printer, Bell,PauseCircle,PlayCircle} from 'lucide-react';
import {invoke} from './printBridge.mjs';
import {groups,overview,support,suggestion,resolveMenuRoute,menuAllowed,searchMenu,windowsPrimaryRoutes,windowsSettingsRoutes,windowsCatalogRoutes} from './merchantNavigation.mjs';
import './merchant-navigation.css';
import OperationalShortcuts from './OperationalShortcuts.jsx';
import WindowsTopStatus from './WindowsTopStatus.jsx';
import {CommercialBillingNotice} from './BillingStatus.jsx';
const icons={operation:ShoppingBag,menu:Utensils,delivery:Bike,customers:Users,loyalty:Gift,finance:Wallet,integrations:Plug,settings:Settings};
const read=(key,fallback)=>{try{return JSON.parse(localStorage.getItem(key)||'null')??fallback}catch{return fallback}};
const write=(key,value)=>{try{localStorage.setItem(key,JSON.stringify(value))}catch{}};
export function MerchantNavigation({routeId,onNavigate,allowed,manager,active,admin,driver,featureSettings,stores,selected,onStoreChange,userId,extra=[],collapsed,onCollapse,theme='light',onThemeChange,email,role,version,onLogout,incidentCount=0,native=false,client,storeLogoUrl=''}){
 const [logoFailed,setLogoFailed]=useState(false);
 const [updateCheck,setUpdateCheck]=useState({state:'idle',message:''});
 const updateLock=useRef(false);
 async function checkForUpdates(){
  if(!native||updateLock.current)return;
  updateLock.current=true;setUpdateCheck({state:'checking',message:'Consultando atualizações assinadas…'});
  try{
   const result=await invoke('check_update');
   const message=typeof result==='string'?result:result==null?'Verificação concluída sem informação de versão.':JSON.stringify(result);
   setUpdateCheck({state:'done',message});
  }catch(e){setUpdateCheck({state:'error',message:String(e?.message||e)})}
  finally{updateLock.current=false}
 }
 useEffect(()=>setLogoFailed(false),[selected,storeLogoUrl]);
 const key='pitacco-navigation:'+String(userId||'local')+':'+String(selected||'none');
 const [query,setQuery]=useState(''),[open,setOpen]=useState([]),[favorites,setFavorites]=useState([]),[accountOpen,setAccountOpen]=useState(false);
 const [smallScreen,setSmallScreen]=useState(()=>typeof window!=='undefined'&&window.matchMedia('(max-width:800px)').matches);
 useEffect(()=>{const media=window.matchMedia('(max-width:800px)');const update=()=>setSmallScreen(media.matches);media.addEventListener('change',update);return()=>media.removeEventListener('change',update)},[]);
 collapsed=collapsed&&!smallScreen;
 const current=resolveMenuRoute(routeId);
 const selectedStore=stores.find(s=>s.id===selected);
 const storeName=selectedStore?.name||'Nenhum estabelecimento selecionado';
 const context={allowed,manager,active,admin,driver,featureSettings};
 const sidebarOnlyRoutes=new Set(['Combos','Histórico de entregas','Desempenho de motoboys','Venda fiado no balcão','Resultado por pedido','Conciliação de repasses']);
 const usable=r=>r.id!=='Atualizações'&&(!native||r.id!=='Relatórios')&&(native||!sidebarOnlyRoutes.has(r.id))&&menuAllowed(r,context);
 const actualGroups=native?[{name:'Cardápio',icon:'menu',items:windowsCatalogRoutes.map(id=>({...resolveMenuRoute(id),label:id==='Produtos'?'Itens do cardápio':'Itens pausados'}))}]:[...groups,...(extra.length?[{name:'Outras funções',icon:'settings',items:extra}]:[])];
 const all=actualGroups.flatMap(g=>g.items);
 useEffect(()=>{setFavorites(read(key+':favorites',[]));setOpen([]);setQuery('');setAccountOpen(false)},[key]);
 const toggle=name=>setOpen(old=>old.includes(name)?old.filter(n=>n!==name):native?[name]:[...old,name]);
 function favorite(id){setFavorites(old=>{const next=old.includes(id)?old.filter(x=>x!==id):[...old,id];write(key+':favorites',next);return next})}
 function go(id){setQuery('');onNavigate(id)}
 const render=(r,Icon=null,compact=false)=> <div className={'mn-item'+(current.id===r.id?' mn-active':'')} key={r.id}><button type="button" className="mn-link" aria-current={current.id===r.id?'page':undefined} title={r.label} aria-label={r.id==='Configurações'?'Configurar impressão e visualizar nota':r.label} onClick={()=>go(r.id)}>{Icon?<Icon size={19}/>:<span className="mn-dot"/>}<span>{r.label}</span>{r.id==='Ocorrências'&&incidentCount>0&&<b className="mn-incident-count">{incidentCount}</b>}</button>{!native&&!compact&&<button type="button" className={'mn-star'+(favorites.includes(r.id)?' is-favorite':'')} aria-label={(favorites.includes(r.id)?'Remover favorito: ':'Fixar favorito: ')+r.label} aria-pressed={favorites.includes(r.id)} onClick={()=>favorite(r.id)}><Star size={15}/></button>}</div>;
 if(driver)return <nav aria-label="Menu principal" className="merchant-nav">{render(resolveMenuRoute('Entregas'),Bike,true)}</nav>;
 return <nav aria-label="Menu principal" className={'merchant-nav mn-compact'+(native?' mn-windows-operational':'')+(collapsed?' mn-collapsed':'')}>
 <div className="mn-top"><button type="button" className="mn-collapse" aria-label={collapsed?'Expandir menu':'Recolher menu'} onClick={onCollapse}>{collapsed?<PanelLeftOpen size={19}/>:<PanelLeftClose size={19}/>}</button></div>
 <div className="mn-store" role="group" aria-label="Identidade do estabelecimento">
  <div className="mn-store-avatar" title={storeName}>{selectedStore&&storeLogoUrl&&!logoFailed?<img className="mn-store-logo" src={storeLogoUrl} alt="Logotipo da loja" onError={()=>setLogoFailed(true)}/>:<Store size={32} aria-hidden="true"/>}</div>
  <strong className="mn-store-name">{storeName}</strong>
  <label className="mn-store-switch"><span>{selected?'Trocar estabelecimento':'Selecionar estabelecimento'}</span><ChevronsUpDown size={15} aria-hidden="true"/><select aria-label="Trocar estabelecimento" value={selected||''} onChange={e=>onStoreChange(e.target.value)}>{!selected&&<option value="">{stores.length?(native?"Selecione a loja deste computador":"Selecione a loja"):"Nenhuma loja vinculada"}</option>}{stores.map(s=><option value={s.id} key={s.id}>{s.name}</option>)}</select></label>
 </div>
 {active&&manager&&client&&!collapsed&&<CommercialBillingNotice key={'billing-'+selected} client={client} storeId={selected} onRegularize={()=>go('Assinaturas')}/>}
 {active&&manager&&client&&<OperationalShortcuts key={selected} client={client} storeId={selected} native={native} collapsed={collapsed} onExpand={onCollapse} canCreate={usable(resolveMenuRoute('Novo Pedido'))} canAccept={allowed('Configurações')} canDispatch={allowed('Entregas')} onNewOrder={()=>go('Novo Pedido')}/>}
 <label className="mn-search"><Search size={17}/><input type="search" aria-label="Buscar funcionalidades" placeholder="Buscar funcionalidades" value={query} onChange={e=>{setQuery(e.target.value);if(collapsed)onCollapse()}}/></label>
 {native&&active&&manager&&client&&<WindowsStorePause key={selected} client={client} storeId={selected} collapsed={collapsed}/>}
 {native&&windowsPrimaryRoutes.map(id=>{const r={...resolveMenuRoute(id),label:id==='Caixa'?'Caixa da loja':'Pedidos'};return usable(r)&&(!query||searchMenu(r,query))?render(r,id==='Caixa'?Wallet:ShoppingBag,true):null})}
 {!native&&usable(overview)&&(!query||searchMenu(overview,query))&&render(overview,LayoutDashboard,true)}
 {!native&&!query&&favorites.some(id=>all.some(r=>r.id===id&&usable(r)))&&<div className="mn-favorites"><small>Favoritos</small>{favorites.map(id=>all.find(r=>r.id===id)).filter(r=>r&&usable(r)).map(r=>render(r,Star))}</div>}
 {actualGroups.map(g=>{const visible=g.items.filter(r=>usable(r)&&(!query||searchMenu(r,query)||searchMenu({label:g.name,id:g.name,tab:g.name},query)));if(!visible.length&&!(g.name==='Configurações'&&(!query||searchMenu({label:'Aparência do painel',id:'Claro Escuro',tab:'Configurações'},query))))return null;
  const Icon=icons[g.icon]||Settings,expanded=!!query||open.includes(g.name),containsCurrent=g.items.some(r=>r.id===routeId);
  return <div key={g.name} className="mn-group"><button type="button" className={'mn-group-button'+(expanded?' mn-expanded':'')+(containsCurrent?' mn-current-group':'')} title={g.name} aria-expanded={expanded&&!collapsed} onClick={()=>{if(collapsed){onCollapse();setOpen(old=>native?[g.name]:old.includes(g.name)?old:[...old,g.name])}else toggle(g.name)}}><Icon size={19}/><span>{g.name}</span>{g.name==='Entregas'&&incidentCount>0&&<b className="mn-incident-count">{incidentCount}</b>}{expanded?<ChevronDown size={15}/>:<ChevronRight size={15}/>}</button>{expanded&&!collapsed&&<div className="mn-submenu">{visible.map(r=>render(r))}{g.name==='Configurações'&&(!query||searchMenu({label:'Aparência do painel',id:'Claro Escuro',tab:'Configurações'},query))&&<div className="mn-theme"><span>Aparência do painel</span><div role="group" aria-label="Modo de aparência"><button type="button" aria-pressed={theme==='light'} onClick={()=>onThemeChange?.('light')}><Sun size={15}/> Claro</button><button type="button" aria-pressed={theme==='dark'} onClick={()=>onThemeChange?.('dark')}><Moon size={15}/> Escuro</button></div></div>}</div>}</div>})}
 {query&&!actualGroups.some(g=>g.items.some(r=>usable(r)&&(searchMenu(r,query)||searchMenu({label:g.name,id:g.name,tab:g.name},query))))&&!searchMenu(overview,query)&&!(usable(support)&&searchMenu(support,query))&&!(!native&&usable(suggestion)&&searchMenu(suggestion,query))&&!(native&&searchMenu({id:'Atualizações',label:'Verificar atualização',tab:'Versão instalada'},query))&&<small className="mn-empty">Nenhuma função encontrada.</small>}
 {native&&windowsSettingsRoutes.map(id=>{const r={...resolveMenuRoute(id),label:id==='Configurações'?'Configurações de impressão':'Alertas e sons'};return usable(r)&&(!query||searchMenu(r,query))?render(r,id==='Configurações'?Printer:Bell,true):null})}
 <div className="mn-support">{native&&(!query||searchMenu({id:'Atualizações',label:'Verificar atualização',tab:'Versão instalada'},query))&&<section className="mn-windows-update" aria-label="Atualizações do Windows">
  <button type="button" className="mn-link" aria-label="Verificar atualização" title={version||'Pitacco Windows'} disabled={updateCheck.state==='checking'} onClick={()=>{if(collapsed)onCollapse();void checkForUpdates()}}><RefreshCw size={18}/><span>{updateCheck.state==='checking'?'Verificando…':'Verificar atualização'}</span></button>
  {!collapsed&&<><small className="mn-installed-version">Versão instalada: {version||'indisponível'}</small>{updateCheck.state!=='idle'&&<small role={updateCheck.state==='error'?'alert':'status'} className="mn-update-feedback">{updateCheck.message}</small>}</>}
 </section>}{usable(support)&&(!query||searchMenu(support,query))&&render(support,Headphones,true)}{!native&&usable(suggestion)&&(!query||searchMenu(suggestion,query))&&render(suggestion,Lightbulb,true)}{!query&&<><button type="button" className="mn-group-button mn-account-button" title="Minha conta" aria-expanded={accountOpen&&!collapsed} onClick={()=>{if(collapsed){onCollapse();setAccountOpen(true)}else setAccountOpen(!accountOpen)}}><UserCircle size={19}/><span>Minha conta</span>{accountOpen?<ChevronDown size={15}/>:<ChevronRight size={15}/>}</button>{accountOpen&&!collapsed&&<div className="mn-account-panel"><small>{email}</small><small>{role}</small><button type="button" className="mn-link" onClick={onLogout}><LogOut size={16}/><span>Sair</span></button></div>}</>}</div>
 {native&&!collapsed&&<div className="mn-theme mn-windows-theme"><span>Modo de exibição</span><div role="group" aria-label="Modo de aparência"><button type="button" aria-pressed={theme==='light'} onClick={()=>onThemeChange?.('light')}><Sun size={15}/> Claro</button><button type="button" aria-pressed={theme==='dark'} onClick={()=>onThemeChange?.('dark')}><Moon size={15}/> Escuro</button></div></div>}
 <small className="mn-provider-credit">Powered by Pitacco</small>
 </nav>;
}
export function MerchantMobileBar({routeId,onNavigate,onMore,menuOpen=false,allowed,manager,active,admin,driver,featureSettings}){
 if(driver)return null;
 const ctx={allowed,manager,active,admin,driver,featureSettings};
 const items=[['Painel','Início',LayoutDashboard],['Pedidos','Pedidos',ShoppingBag],['Entregas','Entregas',Bike],['Caixa','Caixa',Wallet]].filter(([id])=>menuAllowed(resolveMenuRoute(id),ctx));
 return <nav aria-label="Atalhos do celular" className="mn-mobile-bar">{items.map(([id,label,Icon])=><button type="button" key={id} aria-current={resolveMenuRoute(routeId).tab===id?'page':undefined} onClick={()=>onNavigate(id)}><Icon size={21}/><span>{label}</span></button>)}<button type="button" aria-controls="pitacco-store-navigation" aria-expanded={menuOpen} className={menuOpen?'mn-more-open':undefined} onClick={onMore}><Menu size={21}/><span>Mais</span></button></nav>;
}

// Use the existing store-hours RPC, including its revision check and manager authorization.
function WindowsStorePause({client,storeId,collapsed}){
 const [state,setState]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const lock=useRef(false);
 const [header,setHeader]=useState(null);
 useEffect(()=>{const target=document.querySelector('.app>main>header');setHeader(target||null);return()=>setHeader(null)},[]);
 useEffect(()=>{let live=true,running=false;async function refresh(){if(running||lock.current)return;running=true;try{const {data,error}=await client.rpc('pitacco_store_hours_state',{p_store:storeId});if(error)throw error;if(live){setState(data);setError('')}}catch(e){if(live){setState(null);setError(e.message||String(e))}}finally{running=false}}void refresh();const timer=setInterval(refresh,15000);return()=>{live=false;clearInterval(timer)}},[client,storeId]);
 async function toggle(){if(lock.current||!state)return;lock.current=true;setBusy(true);setError('');try{const {data,error}=await client.rpc('pitacco_store_hours_state',{p_store:storeId});if(error)throw error;if(!data||!Array.isArray(data.periods)||typeof data.revision!=='number')throw Error('Horários indisponíveis.');const next=!data.paused;const result=await client.rpc('pitacco_store_hours_save_v2',{p_store:storeId,p_periods:data.periods,p_paused:next,p_expected_revision:data.revision,p_accepts_scheduled:data.current?.accepts_scheduled===true});if(result.error)throw result.error;if(!result.data?.saved)throw Error('Pausa não confirmada.');setState({...data,paused:next,revision:result.data.revision,current:result.data.current});}catch(e){setError(e.message||String(e))}finally{lock.current=false;setBusy(false)}}
 const control=()=> <button type="button" className={state?.paused?'mn-resume':'mn-pause'} disabled={!state||busy} title="Somente novos pedidos do cardápio digital" onClick={toggle}>{state?.paused?<PlayCircle size={19}/>:<PauseCircle size={19}/>}<span>{busy?'Salvando…':state?.paused?'Retomar loja':'Pausar loja'}</span></button>;
 return <><section className="mn-windows-pause">{control()}{!collapsed&&<small>{state?.paused?'Cardápio digital pausado':'Somente cardápio digital'}</small>}{error&&<small role="alert">{error}</small>}</section>{header&&createPortal(<><WindowsTopStatus key={storeId} client={client} storeId={storeId} hours={state} hoursFault={!!error}/><section className="mn-windows-pause mn-header-pause">{control()}<small>{state?.paused?'Cardápio digital pausado':'Somente cardápio digital'}</small></section></>,header)}</>
}
