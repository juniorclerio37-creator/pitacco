import React,{useEffect,useRef,useState} from 'react';
const endpoint='integration-mercado-pago-production-pix';
const labels={authorized:'Autorizado, ainda não enviado',claimed:'Envio em verificação',unknown:'Resultado em verificação',pending:'Aguardando pagamento',in_process:'Em processamento',approved:'Pagamento aprovado',rejected:'Recusado',cancelled:'Cancelado',refunded:'Estornado',charged_back:'Contestação'};
const id=v=>typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v);
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const errorMessage=async r=>{try{const d=await r.error?.context?.json();const reason=d?.reason;if(reason==='payment_not_found')return 'Nenhum pagamento localizado para esta tentativa.';if(typeof reason==='string'&&/^provider_http_[1-5][0-9]{2}(?:_[0-9]{1,6})?$/.test(reason))return 'Mercado Pago respondeu com erro '+reason.replace('provider_http_','').replace('_',' · código ')+'.';if(reason==='credential_mismatch'||reason==='credential_decryption_failed'||reason==='invalid_scope')return 'Falha na validação interna da credencial; contate o suporte.';}catch{}return 'Resultado não confirmado. Consulte a tentativa original.'};
const qrValid=r=>r?.payment_status==='pending'||r?.status==='pending'?typeof r.qr_code==='string'&&r.qr_code.length>=20&&r.qr_code.length<=4096&&typeof r.qr_code_base64==='string'&&r.qr_code_base64.length<=300000&&/^[A-Za-z0-9+/]+={0,2}$/.test(r.qr_code_base64):false;
export default function MerchantMercadoPagoPixPilot({client,storeId}){
 const [status,setStatus]=useState(null),[email,setEmail]=useState(''),[type,setType]=useState('CPF'),[document,setDocument]=useState(''),[consent,setConsent]=useState(false),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[qr,setQr]=useState(null);
 const live=useRef(false),running=useRef(false);
 const invoke=async body=>client.functions.invoke(endpoint,{body:{...body,store_id:storeId}});
 async function refresh(background=false){
  if(running.current)return;running.current=true;if(!background)setBusy(true);
  try{const r=await invoke({action:'status'});if(r.error||typeof r.data?.ready!=='boolean')throw Error('unavailable');
   if(live.current){setStatus(r.data);if(r.data.payment_status!=='pending')setQr(null);if(!background)setMessage('')}
  }catch{if(live.current&&!background){setStatus(null);setQr(null);setMessage('Piloto Pix ainda não liberado ou indisponível para esta sessão.')}}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false}},[client,storeId]);
 useEffect(()=>{
  if(!status?.payment_id||!['pending','in_process'].includes(status.payment_status))return;
  const timer=setInterval(()=>{if(documentVisibility())void refresh(true)},10000);
  return()=>clearInterval(timer);
 },[client,storeId,status?.payment_id,status?.payment_status]);
 function documentVisibility(){return typeof window!=='undefined'&&window.document.visibilityState==='visible'}
 async function create(){
  const retry=status?.retry_available===true&&status.dispatch_state==='unknown'&&uuid(status.attempt_id);
  if(running.current||status?.ready!==true||(!retry&&status.attempt_id)||!id(status.merchant_user_id)||!consent||!/^\S+@\S+\.\S+$/.test(email)||!new RegExp('^\\d{'+(type==='CPF'?11:14)+'}$').test(document))return;
  if(!window.confirm(retry?'Reenviar a MESMA cobrança de R$ 1,00, com os mesmos dados e a mesma chave de idempotência?':'Gerar um Pix REAL de R$ 1,00 para a conta '+status.merchant_user_id+'? O pagamento será realizado por quem escanear o QR Code.'))return;
  running.current=true;setBusy(true);setMessage('');setQr(null);
  try{const r=await invoke({action:retry?'retry':'create',...(retry?{attempt_id:status.attempt_id}:{}),amount_cents:100,merchant_user_id:status.merchant_user_id,confirm:true,payer:{email,identification_type:type,identification_number:document}});
   if(r.error){const reason=await errorMessage(r);throw Error(reason)}
   if(r.data?.environment!=='production'||!uuid(r.data.attempt_id)||!id(r.data.payment_id)||r.data.amount_cents!==100)throw Error('Resultado não confirmado. Consulte a tentativa original.');
   if(live.current){setStatus({...status,attempt_id:r.data.attempt_id,payment_id:r.data.payment_id,payment_status:r.data.status,dispatch_state:'recorded'});setQr(qrValid(r.data)?{code:r.data.qr_code,image:r.data.qr_code_base64}:null);setMessage(qrValid(r.data)?'Pix gerado. Pague em uma conta diferente da recebedora.':'Pagamento registrado. Consulte para recuperar o QR Code, quando disponível.')}
  }catch(e){let latest=null;try{const r=await invoke({action:'status'});if(!r.error&&typeof r.data?.ready==='boolean')latest=r.data}catch{}if(live.current){setStatus(latest);setMessage(e?.message||'Resultado não confirmado. Consulte a tentativa original.')}}
  finally{running.current=false;if(live.current){setBusy(false);setConsent(false);setDocument('');setEmail('')}}
 }
 async function reconcile(){
  if(running.current||!uuid(status?.attempt_id)||!['claimed','unknown','recorded'].includes(status.dispatch_state))return;
  running.current=true;setBusy(true);setMessage('');
  try{const r=await invoke({action:'reconcile',attempt_id:status.attempt_id});
   if(r.error)throw Error(await errorMessage(r));
   if(r.data?.environment!=='production'||r.data.attempt_id!==status.attempt_id||!id(r.data.payment_id)||r.data.amount_cents!==100)throw Error('unconfirmed');
   if(live.current){setStatus({...status,...r.data,qr_code:undefined,qr_code_base64:undefined});setQr(qrValid(r.data)?{code:r.data.qr_code,image:r.data.qr_code_base64}:null);setMessage('Situação consultada diretamente no Mercado Pago.')}
  }catch(e){if(live.current)setMessage(e?.message==='unconfirmed'?'Pagamento não confirmado. Nenhuma cobrança foi reenviada.':e?.message||'Consulta não confirmada.')}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 const retryAvailable=status?.ready===true&&status.retry_available===true&&status.dispatch_state==='unknown'&&uuid(status.attempt_id);
 const canCreate=status?.ready===true&&(!status.attempt_id||retryAvailable)&&id(status.merchant_user_id);
 return <section className="mih-detail" aria-label="Piloto Pix em produção">
  <h4>Pix de homologação · R$ 1,00</h4>
  <p>Produção controlada. Sem pedido, comissão ou Split. Uma única tentativa autorizada.</p>
  {status?.merchant_user_id&&<p>Conta recebedora: {status.merchant_user_id}</p>}
  <p role="status">{busy?'Consultando…':status?.attempt_id?labels[status.payment_status||status.dispatch_state]||'Em verificação':canCreate?'Disponível para gerar':status?'Ainda não liberado':'Situação não confirmada'}</p>
  {canCreate&&<>{retryAvailable&&<p>Para reenviar a tentativa original, informe exatamente o mesmo e-mail e documento usados anteriormente. Não será criada outra referência de pagamento.</p>}<label>E-mail do pagador<input type="email" autoComplete="off" value={email} onChange={e=>setEmail(e.target.value)} disabled={busy}/></label><label>Documento do pagador<select value={type} onChange={e=>{setType(e.target.value);setDocument('')}} disabled={busy}><option>CPF</option><option>CNPJ</option></select></label><label>Número<input inputMode="numeric" autoComplete="off" value={document} maxLength={type==='CPF'?11:14} onChange={e=>setDocument(e.target.value.replace(/\D/g,''))} disabled={busy}/></label><label><input type="checkbox" checked={consent} onChange={e=>setConsent(e.target.checked)} disabled={busy}/> {retryAvailable?'Autorizo reenviar a mesma cobrança real de R$ 1,00.':'Autorizo gerar uma cobrança real de R$ 1,00 para esta conta recebedora.'}</label><button type="button" disabled={!consent||busy||!email||document.length!==(type==='CPF'?11:14)} onClick={()=>void create()}>{retryAvailable?'Reenviar tentativa original':'Gerar Pix real de R$ 1,00'}</button></>}
  {status?.payment_id&&<p>ID do pagamento: {status.payment_id}</p>}
  {status?.webhook_verified_at&&status.webhook_verified_status===status.payment_status&&<p role="status">Pagamento sincronizado automaticamente pelo webhook do Mercado Pago.</p>}
  {qr&&<div><img src={'data:image/png;base64,'+qr.image} alt="QR Code Pix do piloto" width="200" height="200"/><label>Pix Copia e Cola<textarea readOnly value={qr.code}/></label><button type="button" className="secondary" onClick={()=>void navigator.clipboard.writeText(qr.code).then(()=>setMessage('Código copiado.'),()=>setMessage('Selecione e copie o código acima.'))}>Copiar Pix</button></div>}
  {status?.attempt_id&&['claimed','unknown','recorded'].includes(status.dispatch_state)&&<button type="button" disabled={busy} onClick={()=>void reconcile()}>Consultar pagamento no Mercado Pago</button>}
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
