import './merchant-team.css';
import MerchantNewOrder from './MerchantNewOrder.jsx';
import './merchant-navigation.css';
import React,{useEffect,useRef,useState} from 'react';
import StaffKitchenWorkspace from './StaffKitchenWorkspace.jsx';
import {applyStaffRoute,readStaffRoute,staffRouteSurface} from './staffSessionRouting.mjs';
import './staff-kitchen.css';

// Restricted session routing; enabled only in explicitly approved builds.
export default function StaffSessionGate({client,legacy,nativeLogin,ordersDevice=false}){
 const [identity,setIdentity]=useState(undefined),[snapshot,setSnapshot]=useState(null),[storeId,setStoreId]=useState(''),[error,setError]=useState(''),[busy,setBusy]=useState(false),[retry,setRetry]=useState(0);
 const scope=useRef(null),currentUid=useRef(undefined),authEpoch=useRef(0),restrictedRoute=useRef(null),exitBlocked=useRef(false);
 const [signOutBlocked,setSignOutBlocked]=useState(false);
 useEffect(()=>{
  let live=true,events=0;
  const receive=session=>{
   if(!live)return;
   const uid=session?.user?.id||null;
   if(currentUid.current===uid)return;
   currentUid.current=uid;authEpoch.current++;restrictedRoute.current=null;exitBlocked.current=false;setSignOutBlocked(false);
   scope.current?.controller?.abort();scope.current=null;
   setIdentity({uid,epoch:authEpoch.current});setSnapshot(null);setStoreId('');setError('');
  };
  const {data:{subscription}}=client.auth.onAuthStateChange((_event,s)=>{events++;receive(s)});
  const initialEvents=events;
  client.auth.getSession().then(({data,error})=>{if(!live||events!==initialEvents)return;if(error){setError('Não foi possível recuperar a sessão.');return;}receive(data.session)}).catch(()=>{if(live&&events===initialEvents)setError('Não foi possível recuperar a sessão.')});
  return()=>{live=false;subscription.unsubscribe();scope.current?.controller?.abort();scope.current=null};
 },[client]);
 useEffect(()=>{
  if(!identity?.uid||exitBlocked.current)return;
  const {uid,epoch}=identity;
  const current={uid,epoch,active:true,controller:null,route:null};scope.current=current;
  async function resolve(){
   if(!current.active||current.controller||exitBlocked.current)return;
   const controller=new AbortController();current.controller=controller;
   const timeout=setTimeout(()=>controller.abort(),10000);
   const valid=()=>current.active&&!exitBlocked.current&&scope.current===current&&currentUid.current===uid&&authEpoch.current===epoch;
   try{
    const next=await readStaffRoute(client,controller.signal);
    if(!valid()||controller.signal.aborted)return;
    current.route=applyStaffRoute(restrictedRoute.current||current.route,next);
    if(current.route.mode==='staff')restrictedRoute.current=current.route;
    setSnapshot({uid,epoch,route:current.route});
    setStoreId(old=>next.mode==='staff'?(next.workspaces.some(s=>s.store_id===old)?old:next.workspaces[0]?.store_id||''):'');
    setError('');
   }catch{if(valid()){setSnapshot(null);setError('Não foi possível confirmar seu acesso. Tente novamente.');}}
   finally{clearTimeout(timeout);if(current.controller===controller)current.controller=null}
  }
  void resolve();
  // For a restricted session, re-check revocation without mounting a merchant workspace.
  const timer=setInterval(()=>{if(current.route?.mode==='staff'&&document.visibilityState!=='hidden')void resolve()},15000);
  const visible=()=>{if(document.visibilityState!=='hidden'&&current.route?.mode==='staff')void resolve()};
  document.addEventListener('visibilitychange',visible);
  return()=>{current.active=false;current.controller?.abort();clearInterval(timer);document.removeEventListener('visibilitychange',visible);if(scope.current===current)scope.current=null};
 },[client,identity,retry]);
 async function login(e){
  e.preventDefault();if(busy)return;setBusy(true);setError('');
  try{const data=new FormData(e.currentTarget);const email=String(data.get('email')).trim();
   if(nativeLogin)nativeLogin.choose(data.get('rememberLogin')==='on',email);
   const {error}=await client.auth.signInWithPassword({email,password:String(data.get('password'))});if(error)throw error;
  }catch{setError('Não foi possível entrar. Confira e-mail e senha.')}finally{setBusy(false)}
 }
 async function exit(){
  if(busy)return;setBusy(true);setError('');
  // Remove order data immediately, even if sign-out fails.
  exitBlocked.current=true;setSignOutBlocked(true);setSnapshot(null);if(scope.current){scope.current.active=false;scope.current.controller?.abort();}
  try{const {error}=await client.auth.signOut(nativeLogin?{scope:'local'}:undefined);if(error)throw error;}catch{setError('Não foi possível sair. Tente novamente.');}finally{setBusy(false)}
 }
 const route=!signOutBlocked&&snapshot&&identity&&snapshot.uid===identity.uid&&snapshot.epoch===identity.epoch?snapshot.route:null;
 const surface=identity?.uid?staffRouteSurface(route,ordersDevice):'pending';
 if(surface==='legacy')return legacy();
 if(surface==='blocked-device')return <main className="staff-kitchen staff-login"><img width="180" src="/pitacco-brand-013.svg" alt="Pitacco"/><h2>Acesso de funcionário</h2><p role="alert">Use o aplicativo Pitacco Pedidos instalado no celular ou tablet Android para trabalhar. Este painel não oferece acesso operacional de funcionário.</p><p>Entre no aplicativo com o mesmo e-mail e senha cadastrados.</p>{error&&<p role="alert">{error}</p>}<button className="secondary" disabled={busy} onClick={()=>void exit()}>Sair</button></main>;
 if(surface==='staff'){
  const store=route.workspaces.find(s=>s.store_id===storeId);
  return <><div className="staff-kitchen"><div className="staff-kitchen-toolbar"><strong>Área de funcionários</strong><button className="secondary" disabled={busy} onClick={()=>void exit()}>Sair</button></div>
   {route.workspaces.length>1&&<label>Estabelecimento<select value={storeId} onChange={e=>setStoreId(e.target.value)}>{route.workspaces.map(s=><option key={s.store_id} value={s.store_id}>{s.store_name}</option>)}</select></label>}
   {!store&&<p role="alert">Nenhuma permissão ativa. Solicite acesso ao responsável pela loja.</p>}</div>
   {store&&store.permissions.length===1&&store.permissions.includes('orders.waiter')?<main className="staff-kitchen"><MerchantNewOrder key={identity.uid+':'+identity.epoch+':'+store.store_id+':waiter'} client={client} storeId={store.store_id} waiter={true}/></main>:store&&<StaffKitchenWorkspace key={identity.uid+':'+identity.epoch+':'+store.store_id+':'+[...store.permissions].sort().join(',')} client={client} storeId={store.store_id} storeName={store.store_name} permissions={store.permissions} onExit={()=>void exit()}/>}</>;
 }
 return <main className="pitacco-auth-screen"><section className="pitacco-auth-card" aria-label="Acesso ao Pitacco"><img className="pitacco-auth-brand" src="/pitacco-brand-013.svg" alt="Pitacco"/>
 {error&&<p className="pitacco-auth-error" role="alert">{error}</p>}
 {identity===undefined?<p role="status">Verificando sessão…</p>:!identity.uid?<form className="pitacco-auth-form" onSubmit={login}><div className="pitacco-auth-heading"><h2>Entrar no Pitacco</h2><p>Bem-vindo! Acesse sua conta para continuar.</p></div><label>E-mail<input required type="email" name="email" autoComplete="username" placeholder="Seu e-mail" defaultValue={nativeLogin?.email||''}/></label><label>Senha<input required type="password" name="password" autoComplete="current-password" placeholder="Sua senha"/></label>{nativeLogin&&<label><input type="checkbox" name="rememberLogin" defaultChecked={nativeLogin.remember}/> {ordersDevice?'Lembrar e-mail':'Salvar login (lembrar e-mail)'}</label>}{ordersDevice&&<p>Você permanece conectado neste dispositivo até sair da conta.</p>}<button type="submit" disabled={busy}>{busy?'Entrando…':'Entrar'}</button>{!ordersDevice&&!nativeLogin&&<p>É lojista e ainda não tem conta? <a href="https://pitacco.com.br/cadastro/">Criar uma conta</a></p>}</form>:<><p role="status">{signOutBlocked?'Sessão bloqueada neste dispositivo. Conclua a saída.':'Confirmando permissões…'}</p>{error&&!signOutBlocked&&<button onClick={()=>setRetry(n=>n+1)}>Tentar novamente</button>}<button className="secondary" disabled={busy} onClick={()=>void exit()}>Sair</button></>}
 </section></main>;
}
