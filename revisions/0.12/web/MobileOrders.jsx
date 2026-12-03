import React,{useEffect,useState} from 'react';
import {Moon,Sun,LogOut,Settings2,ArrowLeft,ShoppingBag} from 'lucide-react';
import Operations from './Operations.jsx';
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
export const ordersAppMode=()=>new URLSearchParams(location.search).get('pitacco_pedidos')==='1';
export default function MobileOrders({client}){
 const [session,setSession]=useState(undefined),[stores,setStores]=useState([]),[storeId,setStoreId]=useState(''),[error,setError]=useState(''),[busy,setBusy]=useState(false),[view,setView]=useState('Pedidos'),[theme,setTheme]=useState(()=>localStorage.getItem('pitacco-orders-theme')||'light');
 const alerts=useMobileOrderAlerts(storeId);
 const [toolsOpen,setToolsOpen]=useState(false),[logoFailed,setLogoFailed]=useState(false);
 const [copy,setCopy]=useState(null);
 const uid=session?.user?.id;
 const access=useStoreManagerAccess(client,uid,storeId);
 const push=useMerchantPush({client,storeId,userId:uid,manager:access.manager});
 const activeStore=stores.find(s=>s.id===storeId);
 const logoPath=access.manager&&validReceiptLogoPath(storeId,activeStore?.logo_path)?activeStore.logo_path:'';
 const logoUrl=logoPath?client.storage.from('pitacco-media').getPublicUrl(logoPath).data?.publicUrl:'';
 useEffect(()=>{setToolsOpen(false);setLogoFailed(false)},[storeId,uid,logoPath]);
 const activeCopy=copy?.storeId===storeId&&copy?.uid===uid?copy:null;
 useEffect(()=>setCopy(null),[storeId,uid]);
 useEffect(()=>{if(!client)return;let live=true;const {data:{subscription}}=client.auth.onAuthStateChange((event,s)=>{if(live)setSession(s)});client.auth.getSession().then(({data,error})=>{if(live){setSession(data.session);if(error)setError(error.message)}});return()=>{live=false;subscription.unsubscribe()}},[client]);
 useEffect(()=>{setStores([]);setStoreId('');setView('Pedidos');if(!uid)return;let live=true;client.rpc('pitacco_my_merchant_stores').then(({data,error})=>{if(!live)return;if(error){setError(error.message);return;}const rows=Array.isArray(data)?data:[];setStores(rows);const saved=localStorage.getItem('pitacco-orders-store:'+uid);setStoreId(rows.some(s=>s.id===saved)?saved:rows.length===1?rows[0].id:'')});return()=>{live=false}},[client,uid]);
 const navigate=target=>setView(target==='Novo Pedido'?'Novo Pedido':'Pedidos');
 async function select(id){if(id===storeId)return;try{await push.clear()}catch(e){setError(e.message||'Não foi possível desativar as notificações da loja anterior.');return}setStoreId(id);setView('Pedidos');if(uid)localStorage.setItem('pitacco-orders-store:'+uid,id)}
 async function signOut(){try{await push.clear()}catch(e){setError(e.message||'Não foi possível desativar notificações.');return}await client.auth.signOut()}
 async function login(e){e.preventDefault();setBusy(true);setError('');try{const form=new FormData(e.currentTarget);const {error}=await client.auth.signInWithPassword({email:String(form.get('email')).trim(),password:String(form.get('password'))});if(error)throw error}catch(e){setError(e.message||'Não foi possível entrar.')}finally{setBusy(false)}}
 return <main className={'pitacco-mobile-orders pitacco-theme-'+theme}>
 <header className="orders-mobile-header">{uid&&access.manager&&activeStore?<>{logoUrl&&!logoFailed?<img className="orders-store-logo" src={logoUrl} alt="Logotipo da loja" onError={()=>setLogoFailed(true)}/>:<span className="orders-store-initial" aria-hidden="true">{activeStore.name?.slice(0,1)||'L'}</span>}<div className="orders-store-identity"><strong>{activeStore.name}</strong><small>Pitacco Pedidos</small></div></>:<div className="orders-store-identity"><strong>Pitacco Pedidos</strong><small>Gestão de pedidos</small></div>}<span className="orders-mobile-spacer"/><button type="button" className="orders-icon-button" aria-label={theme==='dark'?'Ativar modo claro':'Ativar modo escuro'} onClick={()=>{const next=theme==='dark'?'light':'dark';setTheme(next);localStorage.setItem('pitacco-orders-theme',next)}}>{theme==='dark'?<Sun size={20}/>:<Moon size={20}/>}</button>{uid&&<button type="button" className="orders-icon-button" aria-label="Sair da conta" onClick={()=>void signOut()}><LogOut size={20}/></button>}</header>
 {error&&<p role="alert">{error}</p>}
 {!client?<p role="alert">Conexão indisponível.</p>:session===undefined?<p role="status">Conectando…</p>:!uid?<form className="panel orders-mobile-login" onSubmit={login}><div className="orders-login-mark"><ShoppingBag size={28}/></div><h2>Entre na sua loja</h2><p>Gerencie seus pedidos em um só lugar.</p><label>E-mail<input name="email" type="email" autoComplete="username" required/></label><label>Senha<input name="password" type="password" autoComplete="current-password" required/></label><button disabled={busy}>{busy?'Entrando…':'Entrar'}</button></form>:<>
 {(stores.length!==1||!storeId)&&<label className="orders-mobile-store">Estabelecimento<select value={storeId} onChange={e=>select(e.target.value)}><option value="">Selecione a loja</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
 {storeId&&access.manager&&<div className="orders-mobile-tools"><AutomationStatus key={storeId} client={client} storeId={storeId}/><button type="button" className="secondary" aria-expanded={toolsOpen} onClick={()=>setToolsOpen(v=>!v)}><Settings2 size={18}/> Configurações</button></div>}
 {storeId&&access.manager&&toolsOpen&&<section className="orders-device-panel" aria-label="Configurações do aparelho"><MobileAcceptance key={storeId+":acceptance"} client={client} storeId={storeId}/><MobilePrinterSetup key={storeId} storeId={storeId}/><MobilePushSettings push={push}/><button type="button" className="secondary" onClick={alerts.test}>Testar sino + voz</button><p>O teste de áudio não gera pedido nem impressão.</p></section>}
 {storeId&&access.status==='error'&&<button onClick={access.retry}>Tentar verificar acesso novamente</button>}
 {storeId&&access.status==='loading'&&<p role="status">Verificando acesso…</p>}
 {storeId&&access.status==='ready'&&!access.manager&&<p role="alert">Solicite acesso de gestor à loja.</p>}
 {storeId&&access.manager&&<><MobileAutoPrintPanel key={storeId+':'+uid} client={client} storeId={storeId} storeName={activeStore?.name||''} storeLogoPath={logoPath} open={toolsOpen}/>{alerts.error&&<p role="alert">{alerts.error}</p>}{view==='Novo Pedido'&&<button type="button" className="secondary" onClick={()=>navigate('Pedidos')}><ArrowLeft size={18}/> Voltar aos pedidos</button>}{activeCopy&&<MobileManualCopy key={activeCopy.id} client={client} storeId={storeId} storeName={activeStore?.name||''} storeLogoPath={logoPath} target={activeCopy} onClose={()=>setCopy(null)}/>}<Operations key={storeId} client={client} storeId={storeId} storeName={stores.find(s=>s.id===storeId)?.name||''} manager={true} ordersOnly={true} onMobileArrivals={alerts.announce} onMobileCopy={mobileNative()&&!activeCopy?(id,number)=>setCopy({id,number,storeId,uid}):undefined} view={view==='Novo Pedido'?'Cozinha e expedição':'Pedidos'} navigationSection={view==='Novo Pedido'?'new-order':''} onNavigate={navigate}/></>}
 </>}
 </main>
}

// Connection is informational only: an offline PC never grants Android ownership.
function AutomationStatus({client,storeId}){
 const [status,setStatus]=useState(null),[error,setError]=useState(false);
 useEffect(()=>{let live=true,running=false;async function read(){if(running)return;running=true;try{const {data,error}=await client.rpc('pitacco_windows_connection',{p_store:storeId});if(error||!data||typeof data.printer_computer_bound!=='boolean')throw Error('Vínculo não confirmado');if(live){setStatus(data);setError(false)}}catch{if(live){setStatus(null);setError(true)}}finally{running=false}}void read();const interval=setInterval(read,15000);return()=>{live=false;clearInterval(interval)}},[client,storeId]);
 const bound=status?.printer_computer_bound===true;
 const message=error?'Não foi possível verificar o dispositivo responsável. Automação Android bloqueada.':!status?'Verificando dispositivo responsável…':bound?'Impressão automática: Windows vinculado'+(status.bound_computer_connected?' (online).':' (offline). Não haverá transferência automática.') :status.status==='connected'?'Windows conectado. Automação Android bloqueada.':'Nenhum computador de impressão vinculado. Automação Android ainda indisponível.';
 return <details className="orders-mobile-notice" aria-label="Dispositivo responsável pela automação"><summary>{message}</summary><p>Aceite automático é uma política única da loja, configurável aqui quando nenhum Windows estiver vinculado ou conectado. A fila automática do Android depende de autorização explícita no servidor e vínculo exclusivo. A segunda via é manual e independente.</p></details>
}
