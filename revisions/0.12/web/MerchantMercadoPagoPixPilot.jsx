import React,{useEffect,useRef,useState} from 'react';
const endpoint='integration-mercado-pago-production-pix';
const labels={authorized:'Autorizado, ainda não enviado',claimed:'Envio em verificação',unknown:'Resultado em verificação',pending:'Aguardando pagamento',in_process:'Em processamento',approved:'Pagamento aprovado',rejected:'Recusado',cancelled:'Cancelado',refunded:'Estornado',charged_back:'Contestação'};
const id=v=>typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v);
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const qrValid=r=>r?.payment_status==='pending'||r?.status==='pending'?typeof r.qr_code==='string'&&r.qr_code.length>=20&&r.qr_code.length<=4096&&typeof r.qr_code_base64==='string'&&r.qr_code_base64.length<=300000&&/^[A-Za-z0-9+/]+={0,2}$/.test(r.qr_code_base64):false;
export default function MerchantMercadoPagoPixPilot({client,storeId}){
 const [status,setStatus]=useState(null),[email,setEmail]=useState(''),[type,setType]=useState('CPF'),[document,setDocument]=useState(''),[consent,setConsent]=useState(false),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[qr,setQr]=useState(null);
 const live=useRef(false),running=useRef(false);
 const invoke=async body=>client.functions.invoke(endpoint,{body:{...body,store_id:storeId}});
 async function refresh(){
  if(running.current)return;running.current=true;setBusy(true);
  try{const r=await invoke({action:'status'});if(r.error||typeof r.data?.ready!=='boolean')throw Error('unavailable');
   if(live.current){setStatus(r.data);if(r.data.payment_status!=='pending')setQr(null);setMessage('')}
  }catch{if(live.current){setStatus(null);setQr(null);setMessage('Piloto Pix ainda não liberado ou indisponível para esta sessão.')}}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false}},[client,storeId]);
 async function create(){
  if(running.current||status?.ready!==true||status.attempt_id||!id(status.merchant_user_id)||!consent||!/^\S+@\S+\.\S+$/.test(email)||!new RegExp('^\\d{'+(type==='CPF'?11:14)+'}$').test(document))return;
  if(!window.confirm('Gerar um Pix REAL de R$ 1,00 para a conta '+status.merchant_user_id+'? O pagamento será realizado por quem escanear o QR Code.'))return;
  running.current=true;setBusy(true);setMessage('');setQr(null);
  try{const r=await invoke({action:'create',amount_cents:100,merchant_user_id:status.merchant_user_id,confirm:true,payer:{email,identification_type:type,identification_number:document}});
   if(r.error||r.data?.environment!=='production'||!uuid(r.data.attempt_id)||!id(r.data.payment_id)||r.data.amount_cents!==100||!qrValid(r.data))throw Error('unconfirmed');
   if(live.current){setStatus({...status,attempt_id:r.data.attempt_id,payment_id:r.data.payment_id,payment_status:r.data.status,dispatch_state:'recorded'});setQr({code:r.data.qr_code,image:r.data.qr_code_base64});setMessage('Pix gerado. Pague em uma conta diferente da recebedora.')}
  }catch{if(live.current){setStatus(null);setMessage('Resultado não confirmado. Consulte a situação antes de qualquer nova ação. Não gere outro Pix.')}}
  finally{running.current=false;if(live.current){setBusy(false);setConsent(false);setDocument('');setEmail('')}}
 }
 async function reconcile(){
  if(running.current||!uuid(status?.attempt_id)||!['claimed','unknown','recorded'].includes(status.dispatch_state))return;
  running.current=true;setBusy(true);setMessage('');
  try{const r=await invoke({action:'reconcile',attempt_id:status.attempt_id});
   if(r.error||r.data?.environment!=='production'||r.data.attempt_id!==status.attempt_id||!id(r.data.payment_id)||r.data.amount_cents!==100)throw Error('unconfirmed');
   if(live.current){setStatus({...status,...r.data,qr_code:undefined,qr_code_base64:undefined});setQr(qrValid(r.data)?{code:r.data.qr_code,image:r.data.qr_code_base64}:null);setMessage('Situação consultada diretamente no Mercado Pago.')}
  }catch{if(live.current)setMessage('Pagamento ainda não localizado ou não confirmado. Consulte novamente; nenhuma cobrança foi reenviada.')}
  finally{running.current=false;if(live.current)setBusy(false)}
 }
 const canCreate=status?.ready===true&&!status.attempt_id&&id(status.merchant_user_id);
 return <section className="mih-detail" aria-label="Piloto Pix em produção">
  <h4>Pix de homologação · R$ 1,00</h4>
  <p>Produção controlada. Sem pedido, comissão ou Split. Uma única tentativa autorizada.</p>
  {status?.merchant_user_id&&<p>Conta recebedora: {status.merchant_user_id}</p>}
  <p role="status">{busy?'Consultando…':status?.attempt_id?labels[status.payment_status||status.dispatch_state]||'Em verificação':canCreate?'Disponível para gerar':'Ainda não liberado'}</p>
  {canCreate&&<><label>E-mail do pagador<input type="email" autoComplete="off" value={email} onChange={e=>setEmail(e.target.value)} disabled={busy}/></label><label>Documento do pagador<select value={type} onChange={e=>{setType(e.target.value);setDocument('')}} disabled={busy}><option>CPF</option><option>CNPJ</option></select></label><label>Número<input inputMode="numeric" autoComplete="off" value={document} maxLength={type==='CPF'?11:14} onChange={e=>setDocument(e.target.value.replace(/\D/g,''))} disabled={busy}/></label><label><input type="checkbox" checked={consent} onChange={e=>setConsent(e.target.checked)} disabled={busy}/> Autorizo gerar uma cobrança real de R$ 1,00 para esta conta recebedora.</label><button type="button" disabled={!consent||busy||!email||document.length!==(type==='CPF'?11:14)} onClick={()=>void create()}>Gerar Pix real de R$ 1,00</button></>}
  {status?.payment_id&&<p>ID do pagamento: {status.payment_id}</p>}
  {qr&&<div><img src={'data:image/png;base64,'+qr.image} alt="QR Code Pix do piloto" width="200" height="200"/><label>Pix Copia e Cola<textarea readOnly value={qr.code}/></label><button type="button" className="secondary" onClick={()=>void navigator.clipboard.writeText(qr.code).then(()=>setMessage('Código copiado.'),()=>setMessage('Selecione e copie o código acima.'))}>Copiar Pix</button></div>}
  {status?.attempt_id&&['claimed','unknown','recorded'].includes(status.dispatch_state)&&<button type="button" disabled={busy} onClick={()=>void reconcile()}>Consultar pagamento no Mercado Pago</button>}
  <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação</button>
  {message&&<p role="status">{message}</p>}
 </section>
}
