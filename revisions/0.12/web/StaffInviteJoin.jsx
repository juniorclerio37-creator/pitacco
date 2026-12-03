import React,{useEffect,useRef,useState} from 'react';
import {claimStaffInvite,staffJoinPath} from './staffInviteClient.mjs';
import './staff-kitchen.css';
// Dedicated staging join route. The invitation itself never appears in the URL.
export default function StaffInviteJoin({client}){
 const [session,setSession]=useState(undefined),[mode,setMode]=useState('register'),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState(''),[done,setDone]=useState(false),[code,setCode]=useState('');
 const live=useRef(false),uid=useRef(undefined),lock=useRef(false);
 useEffect(()=>{
  live.current=true;let events=0;
  function receive(s){if(!live.current)return;const next=s?.user?.id||null;if(uid.current!==next){uid.current=next;setCode('');setDone(false)}setSession(s||null)}
  const {data:{subscription}}=client.auth.onAuthStateChange((_event,s)=>{events++;receive(s)});
  const initial=events;
  client.auth.getSession().then(({data,error})=>{if(live.current&&events===initial){if(error){setError('Não foi possível consultar a sessão. Reabra a página.');return}receive(data.session)}}).catch(()=>{if(live.current)setError('Não foi possível consultar a sessão.')});
  return()=>{live.current=false;subscription.unsubscribe()};
 },[client]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setError('');setNotice('');try{await fn()}catch(e){if(live.current)setError(e.message||'Operação indisponível.')}finally{lock.current=false;if(live.current)setBusy(false)}}
 function authenticate(e){
  e.preventDefault();const form=new FormData(e.currentTarget);
  void act(async()=>{
   const email=String(form.get('email')).trim(),password=String(form.get('password'));
   if(mode==='register'){
    if(password.length<8||password!==String(form.get('confirm')))throw Error('Confira a senha e a confirmação (mínimo 8 caracteres).');
    const {data,error}=await client.auth.signUp({email,password,options:{data:{full_name:String(form.get('name')).trim()},emailRedirectTo:new URL(staffJoinPath,window.location.origin).href}});
    if(error)throw Error('Não foi possível cadastrar. Se você já possui conta, entre com seu e-mail e senha.');
    if(live.current&&!data?.session)setNotice('Confira seu e-mail para confirmar a conta. Depois volte a esta página para resgatar o convite.');
   }else{
    const {error}=await client.auth.signInWithPassword({email,password});
    if(error)throw Error('Não foi possível entrar. Confira os dados e confirme seu e-mail.');
   }
  });
 }
 function redeem(e){e.preventDefault();const actor=uid.current;void act(async()=>{
  await claimStaffInvite(client,code);
  if(live.current&&uid.current===actor){setCode('');setDone(true);setNotice('Convite resgatado. Abra o Pitacco Pedidos instalado no seu celular ou tablet Android e entre com esta conta.')}
 })}
 return <main className="staff-kitchen staff-login"><img width="180" src="/pitacco-brand-013.svg" alt="Pitacco"/>
 <h2>Convite de funcionário</h2><p>Use exatamente o e-mail cadastrado pelo responsável da loja. Nenhum acesso é concedido apenas pela criação da conta.</p>
 {notice&&<p role="status">{notice}</p>}{error&&<p role="alert">{error}</p>}
 {session===undefined?<p role="status">Consultando sessão…</p>:!session?<form onSubmit={authenticate}>
 {mode==='register'&&<label>Nome completo<input name="name" required maxLength={120}/></label>}
 <label>E-mail<input name="email" required type="email" autoComplete="username"/></label>
 <label>Senha<input name="password" required type="password" minLength={mode==='register'?8:undefined} autoComplete={mode==='register'?'new-password':'current-password'}/></label>
 {mode==='register'&&<label>Confirmar senha<input name="confirm" required type="password" minLength={8} autoComplete="new-password"/></label>}
 <button disabled={busy}>{mode==='register'?'Criar minha conta':'Entrar'}</button>
 <button type="button" className="secondary" disabled={busy} onClick={()=>{setMode(v=>v==='register'?'login':'register');setNotice('');setError('')}}>{mode==='register'?'Já tenho uma conta':'Criar conta'}</button>
 </form>:<><p>Conta conectada: {session.user.email}</p>{done?<div role="status"><strong>Cadastro concluído</strong><p>Abra o aplicativo Pitacco Pedidos no Android. Use o mesmo e-mail e senha. O painel web não é uma área de trabalho para funcionários.</p></div>:<form onSubmit={redeem}>
 <label>Código de convite<input autoComplete="off" spellCheck={false} required maxLength={48} value={code} onChange={e=>setCode(e.target.value)}/></label>
 <button disabled={busy}>Resgatar convite</button></form>}
 <button className="secondary" disabled={busy} onClick={()=>void act(async()=>{setCode('');setDone(false);const {error}=await client.auth.signOut();if(error)throw Error('Não foi possível sair.');})}>Trocar de conta</button></>}
 </main>;
}
