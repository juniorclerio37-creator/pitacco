// Shared recovery policy for partner deliveries. Only trusted, reconciled provider
// snapshots may drive decisions; the UI must never supply these facts as authority.
// This helper does not cancel orders, allocate couriers, release locks or send alerts.
// Return services are arranged directly between the merchant and the provider.
// No return quotation, purchase, automatic return request, or return charge by Pitacco.
export function partnerDeliveryRecovery(snapshot){
 const hold=(state,reason,priority='normal')=>({state,reason,priority,allowNewDispatch:false});
 if(!snapshot||snapshot.verified!==true||snapshot.bindingVerified!==true)return hold('checking','provider_confirmation_pending');
 const {status,custody,replacement,allAttemptsClosed,chargesResolved}=snapshot;
 if(!['store','courier','returned','delivered','unknown'].includes(custody)||!['active','searching','closed','unknown'].includes(replacement))return hold('checking','unknown_delivery_state');
 // After a return, the provider's status is not physical custody proof.
 if(status==='returning')return hold('attention','return_in_progress','urgent');
 // A canceled/expired status cannot bypass the return safeguards after pickup.
 if(snapshot.pickupConfirmed===true&&status!=='delivered'&&status!=='collected'&&status!=='returned'&&custody!=='returned')return hold('attention','post_pickup_contact_provider','urgent');
 if(status==='returned'||custody==='returned'){
  if(custody!=='returned'||snapshot.physicalReceiptVerified!==true)return hold('attention','return_receipt_pending','urgent');
  if(snapshot.redeliveryApproved!==true)return hold('attention','redelivery_decision_pending','urgent');
 }
 if(status==='delivered'&&custody==='delivered')return hold('delivered','delivery_confirmed');
 if(status==='assigned'||status==='arrived'){
  if(custody==='store')return hold(status==='assigned'?'courier_on_way':'courier_arrived','courier_confirmed');
  return hold('attention','custody_conflict','urgent');
 }
 if(status==='collected'&&custody==='courier')return hold('in_delivery','pickup_confirmed');
 if(!['courier_cancelled','cancelled','expired','searching','returning','returned'].includes(status))return hold('checking','unknown_delivery_state');
 if(custody==='courier'||custody==='unknown'||custody==='delivered'||status==='returning')return hold('attention','package_custody_unresolved','urgent');
 if(replacement==='active'||replacement==='searching')return hold(status==='searching'?'searching':'reassigning','provider_searching');
 if(replacement!=='closed'||allAttemptsClosed!==true)return hold('checking','prior_dispatch_not_closed');
 if(chargesResolved!==true)return hold('attention','prior_charge_unresolved','urgent');
 if(!['courier_cancelled','cancelled','expired','returned'].includes(status))return hold('checking','closure_not_confirmed');
 return {state:'ready_for_requote',reason:'previous_dispatch_closed_package_available',priority:'normal',allowNewDispatch:true};
}
const reasonMessages={
 return_in_progress:'Devolução em andamento informada pelo parceiro. Aguarde o retorno.',
 return_receipt_pending:'Devolução informada. Confira o recebimento físico na loja.',
 redelivery_decision_pending:'Recebimento confirmado. Defina o próximo procedimento sem reenvio automático.',
 post_pickup_contact_provider:'Entrega após coleta requer atendimento. Caso necessário, contrate a devolução diretamente com o parceiro.',
 package_custody_unresolved:'Situação do pacote indefinida. Consulte o parceiro; a devolução não é garantida.',
 prior_charge_unresolved:'Confira as cobranças diretamente com o parceiro antes de nova alocação.'
};
const messages={
 searching:'Aguardando um entregador parceiro aceitar.',
 courier_on_way:'Entregador parceiro a caminho da loja.',
 courier_arrived:'Entregador parceiro chegou à loja.',
 reassigning:'Entregador desistiu. O parceiro está buscando outro entregador.',
 attention:'Atenção: a entrega precisa de verificação antes de uma nova solicitação.',
 ready_for_requote:'Busca encerrada. Confira o pedido e solicite uma nova cotação.',
 in_delivery:'Pedido coletado pelo entregador parceiro.'
};
// One stable key per trusted delivery transition. Persist/deduplicate at the
// visual state outbox before fanout to web, Windows and Android. Never include PII.
export function partnerDeliveryNotice(previous,current,{deliveryId,revision}={}){
 if(!current||(previous?.state===current.state&&previous?.reason===current.reason)||!Object.hasOwn(messages,current.state)||typeof deliveryId!=='string'||!/^[a-zA-Z0-9_-]{1,128}$/.test(deliveryId)||!Number.isSafeInteger(revision)||revision<1)return null;
 // Only known reason transitions alter the message; avoid arbitrary provider text.
 const reason=Object.hasOwn(reasonMessages,current.reason)&&current.state==='attention'?current.reason:null;
 if(previous?.state===current.state&&!reason)return null;
 return {dedupeKey:deliveryId+':'+revision+':'+current.state+(reason?':'+reason:''),state:current.state,priority:current.priority,channel:'order_card',text:reason?reasonMessages[reason]:messages[current.state]};
}
