import React,{useEffect,useState} from 'react';
import {Bell,LogOut,Moon,Sun,Printer,History,ShoppingBag} from 'lucide-react';
import Operations from './Operations.jsx';
import OperationalShortcuts from './OperationalShortcuts.jsx';
import {useStoreManagerAccess} from './storeAccess.mjs';
import {CommercialBillingNotice} from './BillingStatus.jsx';
import {MobilePrintPanel} from './MobilePrintPanel.jsx';
import './merchant-navigation.css';
import './mobile-orders.css';

export default function MobileOrdersApp({client}){
 const [session,setSession]=useState(undefined),[stores,setStores]=useState([]),[selected,setSelected]=useState(''),[loading,setLoading]=useState(true),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const [route,setRoute]=useState('Pedidos'),[revision,setRevision]=useState(0);
 const [theme,setTheme]=useState(()=>{try{return localStorage.getItem('pitacco-pedidos-theme')==='dark'?'dark':'light'}catch{return 'light'}});
 useEffect(()=>{let live=true;client.auth.getSession().then(({data,error})=>{if(live){setSession(data?.session||null);if(error)setError(error.message)}});const {data:{subscription}}=client.auth.onAuthStateChange((event,next)=>{if(live)setSession(next)});return()=>{live=false;subscription.unsubscribe()}},[client]);
 useEffect(()=>{let live=true;setStores([]);setSelected('');setRoute('Pedidos');setLoading(true);if(!session?.user?.id){setLoading(false);return}client.rpc('pitacco_my_merchant_stores').then(({data,error})=>{if(!live)return;if(error){setError(error.message);setLoading(false);return}const rows=Array.isArray(data)?data:[];setStores(rows);let saved='';try{saved=localStorage.getItem('pitacco-pedidos-store:'+session.user.id)||''}catch{}setSelected(rows.some(s=>s.id===saved)?saved:rows.length===1?rows[0].id:'');setLoading(false)}).catch(e=>{if(live){setError(e.message);setLoading(false)}});return()=>{live=false}},[client,session?.user?.id]);
 const access=useStoreManagerAccess(client,session?.user?.id,selected);
 const [features,setFeatures]=useState(null);
 useEffect(()=>{let live=true;setFeatures(null);if(access.status!=='ready'||!access.manager)return;client.rpc('pitacco_store_features',{p_store:selected}).then(({data,error})=>{if(live)setFeatures({store:selected,data:error?null:data})});return()=>{live=false}},[client,selected,access.status,access.manager]);
 const store=stores.find(s=>s.id===selected),allowed=access.manager&&features?.store===selected&&!!features.data;
 function navigate(next){if(!['Pedidos','Novo Pedido','Histórico'].includes(next))return;setRoute(next);setRevision(n=>n+1)}
 async function login(event){event.preventDefault();if(busy)return;setBusy(true);setError('');try{const form=new FormData(event.currentTarget);const {error}=await client.auth.signInWithPassword({email:String(form.get('email')).trim(),password:String(form.get('password'))});if(error)throw error}catch(e){setError(e.message||'Não foi possível entrar.')}finally{setBusy(false)}}
 const [printOpen,setPrintOpen]=useState(false);
 useEffect(()=>setPrintOpen(false),[selected,session?.user?.id]);
 function choose(id){setSelected(id);setRoute('Pedidos');try{localStorage.setItem('pitacco-pedidos-store:'+session.user.id,id)}catch{}}
 function toggleTheme(){const next=theme==='dark'?'light':'dark';setTheme(next);try{localStorage.setItem('pitacco-pedidos-theme',next)}catch{}}
 return <main className={'pitacco-mobile-orders pitacco-theme-'+theme}>
 <header className="pmo-header"><div className="pmo-brand"><img src="/pitacco-brand-013.svg" alt="Pitacco"/><strong>Pitacco Pedidos</strong></div><button type="button" aria-label="Alternar tema" onClick={toggleTheme}>{theme==='dark'?<Sun/>:<Moon/>}</button>{session&&<button type="button" aria-label="Sair" onClick={()=>client.auth.signOut()}><LogOut/></button>}</header>
 {error&&<p role="alert" className="notice error">{error}</p>}
 {session===undefined?<p role="status">Carregando sessão…</p>:!session?<form className="panel pmo-login" onSubmit={login}><h2>Entre na sua loja</h2><label className="field">E-mail<input name="email" type="email" autoComplete="username" required/></label><label className="field">Senha<input name="password" type="password" autoComplete="current-password" required/></label><button disabled={busy}>{busy?'Entrando…':'Entrar'}</button></form>:<>
 {loading?<p role="status">Consultando lojas…</p>:<label className="field pmo-store">Estabelecimento<select value={selected} onChange={e=>choose(e.target.value)}><option value="">Selecione a loja</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
 {selected&&access.status==='loading'&&<p role="status">Verificando acesso…</p>}
 {selected&&access.status==='error'&&<p role="alert">Não foi possível verificar o acesso. <button onClick={access.retry}>Tentar novamente</button></p>}
 {selected&&access.status==='ready'&&!access.manager&&<p role="alert">Solicite acesso de gestor para operar os pedidos.</p>}
 {access.manager&&features?.store===selected&&!features.data&&<p role="alert">Não foi possível consultar as funções da loja. Atualize o aplicativo.</p>}
 {store&&allowed&&<div key={selected}>
 <CommercialBillingNotice client={client} storeId={selected} onRegularize={()=>{setError('Regularize a assinatura no painel do lojista.')}}/>
 <OperationalShortcuts client={client} storeId={selected} native={false} collapsed={false} canCreate={false} canAccept={true} canDispatch={true}/>
 <div className="pmo-actions"><button className="secondary" onClick={()=>navigate('Pedidos')}><ShoppingBag size={17}/> Pedidos</button><button className="secondary" onClick={()=>navigate('Histórico')}><History size={17}/> Histórico</button><button className="secondary" aria-expanded={printOpen} onClick={()=>setPrintOpen(v=>!v)}><Printer size={17}/> Impressão</button></div>
 <MobilePrintPanel client={client} store={store} open={printOpen}/>
 <Operations client={client} storeId={selected} storeName={store.name} storeLogoPath={store.logo_path||''} manager={true} mobileOrders={true} navigationKey={revision} view={route==='Novo Pedido'?'Cozinha e expedição':'Pedidos'} navigationSection={route==='Novo Pedido'?'new-order':route==='Histórico'?'history':''} onNavigate={navigate}/>
 </div>}
 </>}
 </main>
}
