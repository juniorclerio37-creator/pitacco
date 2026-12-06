import React,{useEffect,useRef,useState} from 'react';
import {CheckCircle2,ExternalLink,ShieldCheck} from 'lucide-react';
import MerchantMercadoPagoPixPilot from './MerchantMercadoPagoPixPilot.jsx';
import './merchant-modern.css';
import {prepareMpRedirect,takeMpCallback,validMpStatus,isMpCallback,mpOAuthEndpoint} from './mercadoPagoOAuthBrowser.mjs';
function cancelledPixRefundLabel(row){
 if(row.payment_status==='refunded')return 'Devolução registrada pelo Mercado Pago';
 if(row.payment_status==='charged_back')return 'Contestação registrada';
 if(['queued','processing'].includes(row.refund_state))return 'Devolução em processamento';
 if(row.refund_reason==='insufficient_balance')return 'Revisão financeira necessária por saldo insuficiente';
 if(row.refund_reason==='prior_partial_refund')return 'Revisão financeira necessária por devolução parcial';
 return 'Revisão financeira necessária. Confira a devolução no Mercado Pago.';
}

export default function MerchantMercadoPagoSetup({client,storeId,environment='sandbox',showPilot=true,initialStatus=null,onConnectionChanged}){
 const endpoint=mpOAuthEndpoint(environment),production=environment==='production';
 const [status,setStatus]=useState(()=>validMpStatus(initialStatus,environment)?initialStatus:null),[busy,setBusy]=useState(false),[message,setMessage]=useState('');
 const running=useRef(false),live=useRef(false);

 const [pixState,setPixState]=useState(null),[pixBusy,setPixBusy]=useState(false),[pixMessage,setPixMessage]=useState('');
 const pixScope=useRef(null);
 useEffect(()=>{
  const scope={storeId,client};pixScope.current=scope;setPixState(null);setPixBusy(false);setPixMessage('');
  if(production&&!showPilot&&status?.connected===true){
   Promise.resolve(client.rpc('pitacco_mp_commercial_store_status',{p_store:storeId})).then(r=>{if(pixScope.current===scope&&!r.error&&typeof r.data?.available==='boolean'&&typeof r.data?.enabled==='boolean'&&typeof r.data?.active==='boolean')setPixState(r.data)}).catch(()=>{});
  }
  return()=>{if(pixScope.current===scope)pixScope.current=null};
 },[client,storeId,production,showPilot,status?.connected]);
 async function changePix(enabled){
  if(pixBusy||!pixState||(enabled&&!pixState.available))return;
  const scope=pixScope.current;setPixBusy(true);setPixMessage('');
  try{
   const r=enabled&&pixState.refund_consent_required===true
    ?await client.rpc('pitacco_mp_commercial_store_enable_with_refunds',{p_store:storeId})
    :await client.rpc('pitacco_mp_commercial_store_set',{p_store:storeId,p_enabled:enabled});
   if(r.error||r.data?.enabled!==enabled||typeof r.data?.active!=='boolean'||typeof r.data?.available!=='boolean')throw Error('unconfirmed');
   if(enabled&&pixState.refund_consent_required===true&&r.data.refund_authorized!==true)throw Error('refund-consent-unconfirmed');
   if(pixScope.current===scope)setPixState(r.data);
  }catch{if(pixScope.current===scope)setPixMessage('Não foi possível alterar a disponibilidade do Pix. Tente novamente.')}
  finally{if(pixScope.current===scope)setPixBusy(false)}
 }

 async function refresh(){
  if(running.current)return;running.current=true;setBusy(true);
  try{const r=await client.functions.invoke(endpoint,{body:{action:'status',store_id:storeId}});
   if(live.current){setStatus(!r.error&&validMpStatus(r.data,environment)?r.data:null);setMessage(!r.error&&validMpStatus(r.data,environment)?'':'Conexão ainda indisponível para esta loja.')}
  }catch{if(live.current){setStatus(null);setMessage('Não foi possível consultar a conexão.')}}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 useEffect(()=>{live.current=true;if(!validMpStatus(initialStatus,environment))void refresh();return()=>{live.current=false}},[client,storeId,environment]);
 useEffect(()=>{if(validMpStatus(initialStatus,environment)&&!running.current)setStatus(initialStatus)},[initialStatus,environment]);
 async function confirmAccount(accept){
  const pending=status?.pending;
  if(!production||!pending?.pending_confirmation||running.current)return;
  running.current=true;setBusy(true);setMessage('');
  try{
   const r=await client.rpc('pitacco_mp_production_oauth_confirm',{p_store:storeId,p_claim:pending.claim_id,p_merchant_user_id:pending.merchant_user_id,p_accept:accept});
   if(r.error|| (accept?r.data?.connected!==true||r.data?.environment!=='production'||r.data?.payments_enabled!==false||r.data?.split_enabled!==false:r.data?.cancelled!==true))throw Error('unconfirmed');
   if(live.current){setStatus({...status,pending:null,configured:accept,connected:accept});onConnectionChanged?.(accept);}
  }catch{if(live.current)setMessage('Não foi possível confirmar. Atualize a situação e tente novamente.')}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 async function connect(){
  if(!status||status.configured||status.pending||running.current)return;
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

 // Read-only reconciliation view: no refund or charge is initiated here.
 const [reviewRows,setReviewRows]=useState(null),[reviewBusy,setReviewBusy]=useState(false),[reviewError,setReviewError]=useState(false);
 const reviewScope=useRef(null);
 const [cancelledRows,setCancelledRows]=useState(null),[cancelledError,setCancelledError]=useState(false);
 async function refreshReviews(scope=reviewScope.current){
  if(!scope||scope.running)return;scope.running=true;setReviewBusy(true);setReviewError(false);setCancelledError(false);
  try{
   const r=await scope.client.rpc('pitacco_mp_commercial_review_list',{p_store:scope.storeId});
   if(r.error||!Array.isArray(r.data))throw Error('unconfirmed');
   if(reviewScope.current===scope)setReviewRows(r.data.filter(x=>x?.payment_status==='approved'&&x.finalization_state==='review_required'&&Number.isSafeInteger(x.amount_cents)&&x.amount_cents>0&&typeof x.payment_id==='string'));
  }catch{if(reviewScope.current===scope)setReviewError(true)}
  finally{
   try{
    const r=await scope.client.rpc('pitacco_mp_cancelled_payment_review',{p_store:scope.storeId});
    if(r.error||!Array.isArray(r.data))throw Error('unconfirmed');
    if(reviewScope.current===scope)setCancelledRows(r.data.filter(x=>['approved','refunded','charged_back'].includes(x?.payment_status)&&Number.isSafeInteger(x.amount_cents)&&x.amount_cents>0&&typeof x.payment_id==='string'&&typeof x.order_id==='string'));
   }catch{if(reviewScope.current===scope){setCancelledRows(null);setCancelledError(true)}}
   finally{scope.running=false;if(reviewScope.current===scope)setReviewBusy(false)}
  }
 }
 useEffect(()=>{
  const scope={client,storeId,running:false};reviewScope.current=scope;setCancelledRows(null);setCancelledError(false);setReviewRows(null);setReviewBusy(false);setReviewError(false);
  if(production&&!showPilot&&status?.connected===true)void refreshReviews(scope);
  return()=>{if(reviewScope.current===scope)reviewScope.current=null};
 },[client,storeId,production,showPilot,status?.connected]);
 // The payment-method card supplies its own brand header. Never expose the pilot form here.
 // Checkout activation requires the server-backed commercial release and current merchant eligibility.
 if(production&&!showPilot&&status?.connected===true)return <section className="mp-payment-summary" aria-label="Recebimento online Mercado Pago">
  <div className="mp-payment-account">
   <div className="mp-payment-connected" role="status"><CheckCircle2 size={20} aria-hidden="true"/><strong>Conta conectada</strong></div>
   <p className="mp-payment-caption">Conta vinculada para recebimentos online.</p>
  </div>
  <label className="mp-payment-option modern-switch-row">
   <span className="mp-payment-option-copy"><strong>Pix automático</strong><small id="mp-pix-availability">{pixState?.active?'Disponível no cardápio digital.':pixState?.available?'Ative para receber Pix pelo cardápio digital.':pixState?.enabled?'Temporariamente indisponível. Confira a conexão.':'Disponível após a conclusão da integração comercial.'}</small></span>
   <input type="checkbox" role="switch" aria-label="Pix automático" aria-describedby="mp-pix-availability" checked={pixState?.enabled===true} disabled={pixBusy||!pixState||(!pixState.available&&!pixState.enabled)} onChange={e=>void changePix(e.target.checked)}/>
  </label>
  {pixState?.refund_consent_required===true&&<p className="mp-payment-caption">Ao ativar o Pix, você autoriza a devolução integral automática dos pagamentos de novos pedidos cancelados por um gestor. Desativar novas cobranças não interrompe a devolução de pedidos já pagos.</p>}
  {pixState?.refund_consent_required===true&&pixState?.enabled===true&&pixState?.refund_authorized!==true&&<button type="button" className="mp-connect-primary" disabled={pixBusy||!pixState.available} onClick={()=>void changePix(true)}>Ativar Pix com devolução automática</button>}
  {pixMessage&&<p role="status">{pixMessage}</p>}
  {(reviewRows?.length>0||reviewError)&&<section className="mp-payment-account" aria-label="Pagamentos em conferência">
   <strong>Pagamentos em conferência</strong>
   <p>Pix recebido sem pedido confirmado. Confira o pagamento no Mercado Pago antes de tomar uma ação.</p>
   {reviewError&&<small role="status">Não foi possível consultar os pagamentos em conferência.</small>}
   {reviewRows?.map(row=><div key={row.intent_id} className="mp-payment-caption"><strong>{(row.amount_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</strong> · Pagamento {row.payment_id}</div>)}
   <button type="button" className="secondary" disabled={reviewBusy} onClick={()=>void refreshReviews()}>{reviewBusy?'Consultando…':'Atualizar conferência'}</button>
  </section>}
  <section className="mp-payment-account" aria-label="Devoluções de pedidos cancelados">
   <strong>Devoluções de pedidos cancelados</strong>
   <p>Acompanhe o estado da devolução de cada Pix recebido.</p>
   {cancelledError?<small role="status">Não foi possível consultar as devoluções.</small>:cancelledRows===null?<small role="status">Consultando devoluções…</small>:cancelledRows.length===0?<small>Nenhum pagamento cancelado encontrado.</small>:cancelledRows.map(row=><div key={row.intent_id} className="mp-payment-caption"><strong>{(row.amount_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</strong> · Pedido {row.order_id.slice(0,8)} · Pagamento {row.payment_id}<p>{cancelledPixRefundLabel(row)}</p></div>)}
   <button type="button" className="secondary" disabled={reviewBusy} onClick={()=>void refreshReviews()}>{reviewBusy?'Consultando…':'Atualizar devoluções'}</button>
  </section>
 </section>;
 if(production&&!showPilot)return <section aria-label="Conectar Mercado Pago" className="mp-connect-content">
  {status?.pending?.pending_confirmation===true?<>
   <div className="mp-connect-copy"><h4>É esta a sua conta?</h4><p>{status.pending.account_hint||'Conta Mercado Pago · '+status.pending.merchant_user_id}</p><small>Confirme a conta que receberá os pagamentos da loja.</small></div>
   <div className="mp-connect-actions"><button type="button" className="mp-connect-primary" disabled={busy} onClick={()=>void confirmAccount(true)}>Confirmar conta</button><button type="button" className="secondary" disabled={busy} onClick={()=>void confirmAccount(false)}>Usar outra conta</button></div>
  </>:status&&!status.configured&&!status.pending?<>
   <p className="mp-connect-description">Conecte sua conta para receber pagamentos online diretamente no Mercado Pago.</p>
   <button type="button" className="mp-connect-primary" disabled={busy} onClick={()=>void connect()}>{busy?'Conectando…':'Conectar Mercado Pago'}<ExternalLink size={16} aria-hidden="true"/></button>
   <small className="mp-connect-security"><ShieldCheck size={15} aria-hidden="true"/> Autorização segura pelo Mercado Pago. Sem cadastrar credenciais no Pitacco.</small>
  </>:<p role="status">{busy?'Consultando conexão…':status?.configured?'Sua conexão precisa de revisão.':'Conexão indisponível no momento.'}</p>}
  {(!status||message||status.configured&&!status.connected)&&<button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Tentar novamente</button>}
  {message&&<p role="status">{message}</p>}
 </section>;
 return <section aria-label="Conectar Mercado Pago" className="mih-detail">
  <h4>Conecte sua conta Mercado Pago</h4><p>Receba pagamentos diretamente na conta Mercado Pago da sua loja.</p>
  {!production&&<p><strong>Ambiente de teste</strong></p>}{production&&<p>O Pix online no cardápio será disponibilizado após a conclusão da integração. A conexão não ativa o checkout automaticamente.</p>}
  <p role="status">{busy?'Consultando…':status?.connected?'Conta conectada':status?.configured?'Vínculo registrado; precisa de revisão':'Conta não conectada'}</p>
  {production&&status?.pending?.pending_confirmation===true&&<section aria-label="Confirme a conta recebedora"><h4>É esta a sua conta?</h4><p>Conta Mercado Pago: {status.pending.account_hint||'E-mail não disponibilizado'}</p><small>Identificador da conta: {status.pending.merchant_user_id}</small><p>Confirme para vincular esta conta à sua loja. Nenhuma cobrança será realizada.</p><button type="button" disabled={busy} onClick={()=>void confirmAccount(true)}>Confirmar conta</button><button type="button" className="secondary" disabled={busy} onClick={()=>void confirmAccount(false)}>Usar outra conta</button></section>}
  {status&&!status.configured&&!status.pending&&<><button type="button" disabled={busy} onClick={()=>void connect()}>Conectar Mercado Pago</button><small>Você será direcionado ao Mercado Pago para autorizar a conexão com segurança.</small></>}
  {(!status||message||status.configured&&!status.connected)&&<button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação</button>}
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
  if(p.environment==='production')return r.data.pending_confirmation===true&&r.data.connected===false?{pending:true,storeId:p.storeId}:false;
  return r.data?.connected===true;
 }catch{return false}
 finally{p.code='';p.state=''}
}
export function MercadoPagoOAuthCallback({client}){
 const [result,setResult]=useState(null);
 useEffect(()=>{let live=true;if(!callbackTask)callbackTask=finish(client);callbackTask.then(ok=>{if(live)setResult(ok)});return()=>{live=false}},[client]);
 return <main className="mih-shell"><div className="panel"><h2>Mercado Pago</h2>{result?.pending===true?<MerchantMercadoPagoSetup key={result.storeId} client={client} storeId={result.storeId} environment="production" showPilot={false}/>:<p role="status">{result===null?'Confirmando autorização…':result?'Conta de teste conectada com segurança.':'Autorização não confirmada. Volte ao painel e inicie uma nova conexão se necessário.'}</p>}{result!==null&&<a href="/app/">Voltar ao painel do lojista</a>}</div></main>
}
