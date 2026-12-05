import React,{useEffect,useRef,useState} from 'react';
import {CheckCircle2} from 'lucide-react';
import MerchantMercadoPagoPixPilot from './MerchantMercadoPagoPixPilot.jsx';
import {prepareMpRedirect,takeMpCallback,validMpStatus,isMpCallback,mpOAuthEndpoint} from './mercadoPagoOAuthBrowser.mjs';
export default function MerchantMercadoPagoSetup({client,storeId,environment='sandbox',showPilot=true}){
 const endpoint=mpOAuthEndpoint(environment),production=environment==='production';
 const [status,setStatus]=useState(null),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[confirmed,setConfirmed]=useState(false);
 const running=useRef(false),live=useRef(false);
 async function refresh(){
  if(running.current)return;running.current=true;setBusy(true);
  try{const r=await client.functions.invoke(endpoint,{body:{action:'status',store_id:storeId}});
   if(live.current){setStatus(!r.error&&validMpStatus(r.data,environment)?r.data:null);setMessage(!r.error&&validMpStatus(r.data,environment)?'':'Conexão ainda indisponível para esta loja.')}
  }catch{if(live.current){setStatus(null);setMessage('Não foi possível consultar a conexão.')}}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false}},[client,storeId]);
 async function confirmAccount(accept){
  const pending=status?.pending;
  if(!production||!pending?.pending_confirmation||running.current)return;
  if(accept&&!window.confirm('Confirmar esta conta como recebedora da sua loja?'))return;
  running.current=true;setBusy(true);setMessage('');
  try{
   const r=await client.rpc('pitacco_mp_production_oauth_confirm',{p_store:storeId,p_claim:pending.claim_id,p_merchant_user_id:pending.merchant_user_id,p_accept:accept});
   if(r.error|| (accept?r.data?.connected!==true||r.data?.environment!=='production'||r.data?.payments_enabled!==false||r.data?.split_enabled!==false:r.data?.cancelled!==true))throw Error('unconfirmed');
   if(live.current)setStatus({...status,pending:null,configured:accept,connected:accept});
  }catch{if(live.current)setMessage('Não foi possível confirmar. Atualize a situação e tente novamente.')}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 async function connect(){
  if(!status||status.configured||status.pending||!confirmed||running.current)return;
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
 // The payment-method modal has its own brand header. Do not repeat it, or expose the pilot form.
 // Checkout activation stays disabled until a server-backed commercial capability is implemented.
 if(production&&!showPilot&&status?.connected===true)return <section className="mp-payment-summary" aria-label="Recebimento online Mercado Pago">
  <div className="mp-payment-account">
   <div className="mp-payment-connected" role="status"><CheckCircle2 size={20} aria-hidden="true"/><strong>Conta conectada</strong></div>
   <p className="mp-payment-caption">Receba diretamente na sua conta Mercado Pago.</p>
  </div>
  <label className="mp-payment-option modern-switch-row">
   <span className="mp-payment-option-copy"><strong>Pix automático</strong><small id="mp-pix-availability">Disponível após a conclusão da integração comercial.</small></span>
   <input type="checkbox" role="switch" aria-label="Pix automático" aria-describedby="mp-pix-availability" checked={false} disabled/>
  </label>
 </section>;
 return <section aria-label="Conectar Mercado Pago" className="mih-detail">
  <h4>Conecte sua conta Mercado Pago</h4><p>Receba pagamentos diretamente na conta Mercado Pago da sua loja.</p>
  <p><strong>{production?'Conexão oficial':'Ambiente de teste'}</strong> · Split desativado</p>{production&&<p>O Pix online no cardápio será disponibilizado após a conclusão da integração. A conexão não ativa o checkout automaticamente.</p>}
  <p role="status">{busy?'Consultando…':status?.connected?'Conta conectada':status?.configured?'Vínculo registrado; precisa de revisão':'Conta não conectada'}</p>
  {production&&status?.pending?.pending_confirmation===true&&<section aria-label="Confirme a conta recebedora"><h4>Confirme a conta identificada</h4><p>Conta Mercado Pago: {status.pending.account_hint||'E-mail não disponibilizado'}</p><p>User ID: {status.pending.merchant_user_id}</p><p>Confira os dados antes de vincular esta conta. Nenhuma cobrança será realizada.</p><button type="button" disabled={busy} onClick={()=>void confirmAccount(true)}>Confirmar conta recebedora</button><button type="button" className="secondary" disabled={busy} onClick={()=>void confirmAccount(false)}>Usar outra conta</button></section>}
  {status&&!status.configured&&!status.pending&&<><label><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/> Autorizo a vinculação {production?'da conta da sua loja':'de uma conta de teste'}.</label><button type="button" disabled={busy||!confirmed} onClick={()=>void connect()}>Conectar Mercado Pago</button></>}
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
  {production&&showPilot&&status?.connected===true&&<MerchantMercadoPagoPixPilot key={storeId} client={client} storeId={storeId}/>}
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
  if(r.error||r.data?.environment!==(p.environment||'sandbox')||r.data?.payments_enabled!==false||r.data?.split_enabled!==false)return false;
  if(p.environment==='production')return r.data.pending_confirmation===true&&r.data.connected===false?'pending':false;
  return r.data?.connected===true;
 }catch{return false}
 finally{p.code='';p.state=''}
}
export function MercadoPagoOAuthCallback({client}){
 const [result,setResult]=useState(null);
 useEffect(()=>{let live=true;if(!callbackTask)callbackTask=finish(client);callbackTask.then(ok=>{if(live)setResult(ok)});return()=>{live=false}},[client]);
 return <main className="mih-shell"><div className="panel"><h2>Mercado Pago</h2><p>Autorização da conta</p><p role="status">{result===null?'Confirmando autorização…':result==='pending'?'Conta identificada. Volte ao painel para conferir e confirmar a conta recebedora.':result?'Conta de teste conectada com segurança.':'Autorização não confirmada. Volte ao painel, consulte a situação e inicie uma nova conexão se necessário.'}</p><p>Pagamentos reais e Split continuam desativados.</p>{result!==null&&<a href="/app/">Voltar ao painel do lojista</a>}</div></main>
}
