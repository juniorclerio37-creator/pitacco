import React,{useEffect,useRef,useState,useSyncExternalStore} from 'react';
import {Moon,Sun,LogOut,Settings,ArrowLeft,ShoppingBag,X,Monitor,Volume2} from 'lucide-react';
import Operations from './Operations.jsx';
import {subscribeMobileConnection,mobileConnectionSnapshot} from './mobileConnectionDiagnostics.mjs';
import {useMobileOrderAlerts} from './MobileOrderAlerts.jsx';
import {useStoreManagerAccess} from './storeAccess.mjs';
import './mobile-orders.css';
import MobilePrinterSetup from './MobilePrinterSetup.jsx';
import MobileManualCopy from './MobileManualCopy.jsx';
import MobileAcceptance from './MobileAcceptance.jsx';
import MobileAutoPrintPanel from './MobileAutoPrintPanel.jsx';
import {useMerchantPush,MobilePushSettings} from './MobilePushSettings.jsx';
import {mobileNative} from './mobilePrintBridge.mjs';
import {validReceiptLogoPath} from './receiptBranding.mjs';
import {useOrdersAppUpdate,OrdersUpdateBanner,OrdersUpdateSettings} from './MobileOrdersUpdate.jsx';
export const ordersAppMode=()=>new URLSearchParams(location.search).get('pitacco_pedidos')==='1';
export default function MobileOrders({client,nativeLogin}){
 const [session,setSession]=useState(undefined),[stores,setStores]=useState([]),[storeId,setStoreId]=useState(''),[error,setError]=useState(''),[busy,setBusy]=useState(false),[view,setView]=useState('Pedidos'),[theme,setTheme]=useState(()=>localStorage.getItem('pitacco-orders-theme')||'light');
 const [sound,setSound]=useState(()=>localStorage.getItem('pitacco-orders-sound')!=='off');
 const alerts=useMobileOrderAlerts(storeId,sound);
 const appUpdate=useOrdersAppUpdate();
 const dialog=useRef(null);
 const [sync,setSync]=useState(null);
 const [toolsOpen,setToolsOpen]=useState(false),[logoFailed,setLogoFailed]=useState(false);
 const [copy,setCopy]=useState(null);
 useEffect(()=>{const d=dialog.current;if(!d)return;if(toolsOpen&&!d.open)d.showModal();else if(!toolsOpen&&d.open)d.close()},[toolsOpen]);
 const uid=session?.user?.id;
 const access=useStoreManagerAccess(client,uid,storeId);
 const push=useMerchantPush({client,storeId,userId:uid,manager:access.manager});
 const activeStore=stores.find(s=>s.id===storeId);
 const logoPath=access.manager&&validReceiptLogoPath(storeId,activeStore?.logo_path)?activeStore.logo_path:'';
 const logoUrl=logoPath?client.storage.from('pitacco-media').getPublicUrl(logoPath).data?.publicUrl:'';
 useEffect(()=>{setToolsOpen(false);setLogoFailed(false)},[storeId,uid,logoPath]);
 const activeCopy=copy?.storeId===storeId&&copy?.uid===uid?copy:null;
 useEffect(()=>{setCopy(null);setSync(null)},[storeId,uid]);
 useEffect(()=>{if(!client)return;let live=true,events=0;const {data:{subscription}}=client.auth.onAuthStateChange((_event,s)=>{events++;if(live)setSession(s)});const initialEvents=events;client.auth.getSession().then(({data,error})=>{if(!live||events!==initialEvents)return;if(error){setError(error.message);return}setSession(data.session)}).catch(()=>{if(live&&events===initialEvents)setError('Não foi possível recuperar a sessão. Verifique a conexão.');});return()=>{live=false;subscription.unsubscribe()}},[client]);
 useEffect(()=>{setStores([]);setStoreId('');setView('Pedidos');if(!uid)return;let live=true;client.rpc('pitacco_my_merchant_stores').then(({data,error})=>{if(!live)return;if(error){setError(error.message);return;}const rows=Array.isArray(data)?data:[];setStores(rows);const saved=localStorage.getItem('pitacco-orders-store:'+uid);setStoreId(rows.some(s=>s.id===saved)?saved:rows.length===1?rows[0].id:'')});return()=>{live=false}},[client,uid]);
 const navigate=target=>setView(target==='Novo Pedido'?'Novo Pedido':'Pedidos');
 async function select(id){if(id===storeId)return;try{await push.clear()}catch(e){setError(e.message||'Não foi possível desativar as notificações da loja anterior.');return}setStoreId(id);setToolsOpen(false);setView('Pedidos');if(uid)localStorage.setItem('pitacco-orders-store:'+uid,id)}
 async function signOut(){try{await push.clear()}catch(e){setError(e.message||'Não foi possível desativar notificações.');return}const {error}=await client.auth.signOut({scope:'local'});if(error){setError(error.message);return}setToolsOpen(false)}
 async function login(e){e.preventDefault();setBusy(true);setError('');try{const form=new FormData(e.currentTarget);const email=String(form.get('email')).trim();if(nativeLogin)nativeLogin.choose(form.get('rememberLogin')==='on',email);const {error}=await client.auth.signInWithPassword({email,password:String(form.get('password'))});if(error)throw error}catch(e){setError(e.message||'Não foi possível entrar.')}finally{setBusy(false)}}
 return <main className={'pitacco-mobile-orders pitacco-theme-'+theme}>
 <div className="orders-mobile-header" role="banner">
 <div className="orders-brand"><img src="/pitacco-windows-icon.svg" alt=""/><div><strong>Pitacco</strong><small>Pedidos</small></div></div>
 {uid&&activeStore&&access.manager&&<div className="orders-shop">{logoUrl&&!logoFailed?<img className="orders-store-logo" src={logoUrl} alt="Logotipo da loja" onError={()=>setLogoFailed(true)}/>:<span className="orders-store-initial" aria-hidden="true">{activeStore.name?.slice(0,1)||'L'}</span>}<div className="orders-store-identity"><strong>{activeStore.name}</strong><small><i className="orders-connection-dot" data-connected={sync?.storeId===storeId&&sync?.status==='Conectado · sincronização ativa'}/>{sync?.storeId===storeId&&sync?.status==='Conectado · sincronização ativa'?'Conectado':sync?.storeId===storeId&&sync?.status?.startsWith('Pedidos sincronizados')?'Dados complementares pendentes':sync?.storeId===storeId&&sync?.status?.includes('pendente')?'Sincronização pendente':'Sincronizando…'}</small></div></div>}
 <button type="button" className="orders-icon-button orders-gear" aria-label="Configurações" aria-haspopup="dialog" aria-expanded={toolsOpen} onClick={()=>setToolsOpen(true)}><Settings size={22}/></button>
 </div>
 <OrdersUpdateBanner update={appUpdate} onOpen={()=>setToolsOpen(true)}/>
 <dialog ref={dialog} className="orders-settings-dialog" aria-labelledby="orders-settings-title" onCancel={()=>setToolsOpen(false)} onClose={()=>setToolsOpen(false)} onClick={e=>{if(e.target===e.currentTarget)setToolsOpen(false)}}>
 <div className="orders-settings-body">
 <div className="orders-settings-head"><h2 id="orders-settings-title">Configurações</h2><button type="button" className="orders-icon-button" aria-label="Fechar configurações" onClick={()=>setToolsOpen(false)}><X size={21}/></button></div>
 <button type="button" className="orders-settings-row" onClick={()=>{const next=theme==='dark'?'light':'dark';setTheme(next);localStorage.setItem('pitacco-orders-theme',next)}}>{theme==='dark'?<Sun size={20}/>:<Moon size={20}/>}<span><strong>Aparência</strong><small>{theme==='dark'?'Modo escuro':'Modo claro'}</small></span><b>{theme==='dark'?'Claro':'Escuro'}</b></button>
 <OrdersUpdateSettings update={appUpdate}/>
 {uid&&<label className="orders-mobile-store">Estabelecimento<select value={storeId} onChange={e=>void select(e.target.value)}><option value="">Selecione a loja</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
 {storeId&&access.manager&&<>
 {toolsOpen&&<><AutomationStatus key={storeId} client={client} storeId={storeId}/>
 <section className="orders-device-panel" aria-label="Configurações do aparelho">
 <MobileAcceptance key={storeId+":acceptance"} client={client} storeId={storeId}/>
 <MobilePrinterSetup key={storeId} storeId={storeId} client={client}/>
 <MobilePushSettings push={push}/>
 <label className="orders-settings-row"><Volume2 size={20}/><span><strong>Som em primeiro plano</strong><small>Sino e voz dos novos pedidos com o app aberto</small></span><input type="checkbox" checked={sound} onChange={e=>{setSound(e.target.checked);localStorage.setItem('pitacco-orders-sound',e.target.checked?'on':'off')}}/></label>
 <button type="button" className="secondary" onClick={alerts.test}>Testar sino + voz</button><p>O teste não gera pedido nem impressão.</p></section></>}
 <MobileAutoPrintPanel key={storeId+':'+uid} client={client} storeId={storeId} storeName={activeStore?.name||''} storeLogoPath={logoPath} open={toolsOpen}/>
 </>}
 {uid&&<><a className="orders-settings-row" href="/app/"><Monitor size={20}/><span><strong>Painel web</strong><small>Abrir painel completo</small></span></a><button type="button" className="orders-settings-row orders-exit" aria-label="Sair da conta" onClick={()=>void signOut()}><LogOut size={20}/><span><strong>Sair da conta</strong></span></button></>}
 {toolsOpen&&<MobileConnectionDiagnostics/>}
 {error&&toolsOpen&&<p role="alert">{error}</p>}
 </div></dialog>
 {error&&<p role="alert">{error}</p>}
 {!client?<p role="alert">Conexão indisponível.</p>:session===undefined?<p role="status">Conectando…</p>:!uid?<form className="panel orders-mobile-login" onSubmit={login}><div className="orders-login-mark"><ShoppingBag size={28}/></div><h2>Entre na sua loja</h2><p>Gerencie seus pedidos em um só lugar.</p><label>E-mail<input name="email" type="email" autoComplete="username" defaultValue={nativeLogin?.email||''} required/></label><label>Senha<input name="password" type="password" autoComplete="current-password" required/></label>{nativeLogin&&<label><input type="checkbox" name="rememberLogin" defaultChecked={nativeLogin.remember}/> Lembrar e-mail</label>}<p>Você permanece conectado neste dispositivo até sair da conta.</p><button disabled={busy}>{busy?'Entrando…':'Entrar'}</button></form>:<>
 {!storeId&&stores.length>0&&<button type="button" className="secondary orders-select-store" onClick={()=>setToolsOpen(true)}>Selecionar estabelecimento</button>}
 {storeId&&access.status==='error'&&<button onClick={access.retry}>Tentar verificar acesso novamente</button>}
 {storeId&&access.status==='loading'&&<p role="status">Verificando acesso…</p>}
 {storeId&&access.status==='ready'&&!access.manager&&<p role="alert">Solicite acesso de gestor à loja.</p>}
 {storeId&&access.manager&&<>{sync?.storeId===storeId&&sync.error&&<p className="notice error orders-sync-warning" role="alert">{sync.error} Os dados exibidos podem estar desatualizados.</p>}{alerts.error&&<p role="alert">{alerts.error}</p>}{view==='Novo Pedido'&&<button type="button" className="secondary" onClick={()=>navigate('Pedidos')}><ArrowLeft size={18}/> Voltar aos pedidos</button>}{activeCopy&&<MobileManualCopy key={activeCopy.id} client={client} storeId={storeId} storeName={activeStore?.name||''} storeLogoPath={logoPath} target={activeCopy} onClose={()=>setCopy(null)}/>}<Operations key={storeId} client={client} storeId={storeId} storeName={stores.find(s=>s.id===storeId)?.name||''} manager={true} ordersOnly={true} onMobileStatus={setSync} onMobileArrivals={alerts.announce} onMobileCopy={mobileNative()&&!activeCopy?(id,number)=>setCopy({id,number,storeId,uid}):undefined} view={view==='Novo Pedido'?'Cozinha e expedição':'Pedidos'} navigationSection={view==='Novo Pedido'?'new-order':''} onNavigate={navigate}/></>}
 </>}
 </main>
}

// Windows presence remains informational; it does not control individual print queues.
function AutomationStatus({client,storeId}){
 const [status,setStatus]=useState(null),[error,setError]=useState(false);
 useEffect(()=>{let live=true;async function read(){try{const {data,error}=await client.rpc('pitacco_windows_connection',{p_store:storeId});if(error)throw error;if(live){setStatus(data);setError(false)}}catch{if(live){setStatus(null);setError(true)}}}void read();return()=>{live=false}},[client,storeId]);
 const message=error?'Não foi possível verificar a conexão do Windows.':!status?'Consultando conexão…':status.status==='connected'?'Windows conectado.':'Windows não detectado online.';
 return <details className="orders-mobile-notice" aria-label="Conexão dos aparelhos"><summary>{message}</summary><p>Todos os aparelhos autorizados compartilham os mesmos pedidos. A impressão automática é configurada por aparelho e setor; não depende da presença do Windows. O aceite automático continua sendo uma política única da loja.</p></details>
}

function MobileConnectionDiagnostics(){
 const rows=useSyncExternalStore(subscribeMobileConnection,mobileConnectionSnapshot);
 return <details className="orders-mobile-notice"><summary>Diagnóstico da conexão</summary>
 <p>Últimas falhas desta sessão. Nenhum token, senha, corpo de pedido ou dado de cliente é registrado.</p>
 {rows.length===0?<p>Nenhuma falha de API registrada nesta sessão.</p>:<ol>{rows.map((row,i)=><li key={i}><strong>{row.result}</strong><br/>{row.method} {row.endpoint}<br/>{new Date(row.at).toLocaleTimeString('pt-BR')} · {row.ms} ms</li>)}</ol>}
 </details>;
}
