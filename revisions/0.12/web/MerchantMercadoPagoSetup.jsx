import React,{useEffect,useRef,useState} from 'react';
import {prepareMpRedirect,takeMpCallback,validMpStatus,isMpCallback,mpOAuthEndpoint} from './mercadoPagoOAuthBrowser.mjs';
export default function MerchantMercadoPagoSetup({client,storeId,environment='sandbox'}){
 const endpoint=mpOAuthEndpoint(environment),production=environment==='production';
 const [status,setStatus]=useState(null),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[confirmed,setConfirmed]=useState(false);
 const running=useRef(false),live=useRef(false);
 async function refresh(){
  if(running.current)return;running.current=true;setBusy(true);
  try{const r=await client.functions.invoke(endpoint,{body:{action:'status',store_id:storeId}});
   if(live.current){setStatus(!r.error&&validMpStatus(r.data,environment)?r.data:null);setMessage(!r.error&&validMpStatus(r.data,environment)?'':'Piloto ainda indisponível para esta sessão.')}
  }catch{if(live.current){setStatus(null);setMessage('Não foi possível consultar a conexão de teste.')}}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false}},[client,storeId]);
 async function connect(){
  if(!status||status.configured||!confirmed||running.current)return;
  running.current=true;setBusy(true);setMessage('');
  try{
   const r=await client.functions.invoke(endpoint,{body:{action:'start',store_id:storeId}});
   if(!live.current)return;
   if(r.error)throw Error('unconfirmed');
   const target=prepareMpRedirect(r.data,storeId,window.sessionStorage,Date.now(),environment);
   window.location.assign(target);
  }catch{if(live.current)setMessage('Não foi possível iniciar. Atualize a situação e tente novamente.')}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 return <section aria-label="Conectar Mercado Pago" className="mih-detail">
  <h4>Conecte sua conta Mercado Pago</h4><p>Receba futuramente os pagamentos diretamente na conta da sua loja.</p>
  <p><strong>{production?'Produção controlada':'Ambiente de teste'}</strong> · Nenhuma cobrança real · Split desativado</p>
  <p role="status">{busy?'Consultando…':status?.connected?'Conta conectada':status?.configured?'Vínculo registrado; precisa de revisão':'Conta não conectada'}</p>
  {status&&!status.configured&&<><label><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/> Autorizo a vinculação {production?'da conta real da loja piloto':'de uma conta de teste'}.</label><button type="button" disabled={busy||!confirmed} onClick={()=>void connect()}>Conectar Mercado Pago</button></>}
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
let callbackPayload=null,callbackTask=null;
export function captureMercadoPagoCallback(){
 if(!isMpCallback(window.location))return false;
 try{callbackPayload=takeMpCallback(window.location,window.history,window.sessionStorage)}catch{callbackPayload={error:true}}
 return true;
}
async function finish(client){
 const p=callbackPayload;callbackPayload=null;
 if(!client||!p||p.error)return false;
 try{
  const session=await client.auth.getSession();
  if(session.error||!session.data?.session)return false;
  const r=await client.functions.invoke(mpOAuthEndpoint(p.environment||'sandbox'),{body:{action:'complete',store_id:p.storeId,code:p.code,state:p.state}});
  return !r.error&&r.data?.connected===true&&r.data.environment===(p.environment||'sandbox')&&r.data.payments_enabled===false&&r.data.split_enabled===false;
 }catch{return false}
 finally{p.code='';p.state=''}
}
export function MercadoPagoOAuthCallback({client}){
 const [result,setResult]=useState(null);
 useEffect(()=>{let live=true;if(!callbackTask)callbackTask=finish(client);callbackTask.then(ok=>{if(live)setResult(ok)});return()=>{live=false}},[client]);
 return <main className="mih-shell"><div className="panel"><h2>Mercado Pago</h2><p>Autorização da conta</p><p role="status">{result===null?'Confirmando autorização…':result?'Conta de teste conectada com segurança.':'Autorização não confirmada. Volte ao painel, consulte a situação e inicie uma nova conexão se necessário.'}</p><p>Pagamentos reais e Split continuam desativados.</p>{result!==null&&<a href="/app/">Voltar ao painel do lojista</a>}</div></main>
}
