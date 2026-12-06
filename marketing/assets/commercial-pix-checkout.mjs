// Browser-side payment session; never persist payer CPF or email.
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const keyFor=slug=>'pitacco-mp-checkout:'+slug;
export function loadPixSession(slug,storage=sessionStorage){
 try{const s=JSON.parse(storage.getItem(keyFor(slug))||'null');return s?.slug===slug&&uuid(s.checkoutId)&&hex(s.capability)?{slug,checkoutId:s.checkoutId,capability:s.capability}:null}catch{return null}
}
export function reservePixSession(slug,checkoutId,{storage=sessionStorage,random=crypto}={}){
 if(typeof slug!=='string'||!/^[a-z0-9][a-z0-9-]{2,59}$/.test(slug)||!uuid(checkoutId))throw Error('Checkout inválido.');
 const previous=loadPixSession(slug,storage);
 if(previous){if(previous.checkoutId!==checkoutId)throw Error('Conclua a consulta do Pix anterior.');return previous}
 const capability=Array.from(random.getRandomValues(new Uint8Array(32)),v=>v.toString(16).padStart(2,'0')).join('');
 const s={slug,checkoutId,capability};
 // Fail closed if we cannot recover this payment after reload.
 storage.setItem(keyFor(slug),JSON.stringify(s));
 const saved=loadPixSession(slug,storage);
 if(saved?.capability!==capability)throw Error('Não foi possível guardar a sessão de pagamento.');
 return saved;
}
export function clearCompletedPixSession(session,response,storage=sessionStorage){
 if(response?.checkout_id!==session.checkoutId||response.finalization_state!=='completed'||response.payment_status!=='approved'||!response.order?.order_id||response.order.payment_status!=='paid')return false;
 const saved=loadPixSession(session.slug,storage);
 if(saved?.checkoutId!==session.checkoutId||saved.capability!==session.capability)return false;
 storage.removeItem(keyFor(session.slug));return true;
}
// Only an explicit server-confirmed, unpaid terminal state permits a new attempt.
export function clearUnpaidPixSession(session,response,storage=sessionStorage){
 if(response?.checkout_id!==session.checkoutId||response.restart_allowed!==true||response.finalization_state!=='waiting'||response.order)return false;
 if(!(response.dispatch_state==='recorded'&&['cancelled','rejected'].includes(response.payment_status))&&!(response.dispatch_state==='reserved'&&response.payment_status===null))return false;
 const saved=loadPixSession(session.slug,storage);
 if(saved?.checkoutId!==session.checkoutId||saved.capability!==session.capability)return false;
 storage.removeItem(keyFor(session.slug));return true;
}
export async function requestCommercialPix(session,action,{checkout,payer,fetcher=fetch}={}){
 if(!uuid(session?.checkoutId)||!hex(session.capability)||!['create','status','recover'].includes(action))throw Error('Sessão de pagamento inválida.');
 const body={action,slug:session.slug,checkoutId:session.checkoutId,capability:session.capability};
 if(action==='create'){body.checkout=checkout;body.payer=payer}
 const r=await fetcher('/api/checkout/mercado-pago',{method:'POST',headers:{'content-type':'application/json'},credentials:'same-origin',cache:'no-store',redirect:'error',body:JSON.stringify(body),signal:AbortSignal.timeout(50000)});
 if(!r.ok)throw Error(r.status===429?'Aguarde antes de consultar novamente.':'Pagamento ainda não confirmado. Consulte o mesmo envio.');
 const data=await r.json();
 if(data?.checkout_id!==session.checkoutId||!Number.isSafeInteger(data.amount_cents)||data.amount_cents<=0||!['waiting','completed','review_required'].includes(data.finalization_state))throw Error('Resposta de pagamento inválida.');
 return data;
}
export function pixViewState(data,now=Date.now()){
 const approved=data?.payment_status==='approved',complete=approved&&data.finalization_state==='completed'&&Boolean(data.order?.order_id)&&data.order.payment_status==='paid';
 const left=Math.max(0,Math.ceil((Date.parse(data?.qr_expires_at)-now)/1000)||0);
 const payable=data?.payment_status==='pending'&&data.finalization_state==='waiting'&&left>0&&typeof data.qr_code==='string'&&data.qr_code.length>=20&&data.qr_code.length<=4096&&typeof data.qr_code_base64==='string'&&data.qr_code_base64.length<=300000&&/^[A-Za-z0-9+/]+={0,2}$/.test(data.qr_code_base64);
 const terminal=data?.restart_allowed===true||['cancelled','rejected','refunded','charged_back'].includes(data?.payment_status);
 const label=complete?'Pedido confirmado!':data?.finalization_state==='review_required'?'Pagamento em conferência pela loja':approved?'Pagamento recebido. Confirmando pedido…':terminal?'Pagamento não disponível':payable?'Aguardando pagamento':data?.payment_status==='pending'?'Consultando Pix e validade…':'Verificando pagamento…';
 return {complete,payable:Boolean(payable),seconds:payable?left:0,label,poll:!complete&&!terminal&&data?.finalization_state!=='review_required',...(payable?{code:data.qr_code,image:'data:image/png;base64,'+data.qr_code_base64}:{})};
}
