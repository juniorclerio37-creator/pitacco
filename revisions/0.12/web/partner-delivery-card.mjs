// Visual-only projection for a merchant order card. The trusted server supplies
// the normalized state, provider identity and wait decision; this module never
// creates audio, push, toast, or operational commands.
const states={
 searching:{label:'Buscando entregador',detail:'Aguardando aceitação do parceiro.',tone:'neutral'},
 courier_on_way:{label:'Entregador aceitou',detail:'A caminho da loja para coletar.',tone:'success'},
 courier_arrived:{label:'Entregador chegou',detail:'Aguardando retirada do pedido.',tone:'success'},
 reassigning:{label:'Entregador desistiu',detail:'Aguardando outro entregador do parceiro.',tone:'warning'},
 checking:{label:'Verificando entrega',detail:'Aguardando confirmação do parceiro.',tone:'warning'},
 in_delivery:{label:'Pedido coletado',detail:'Entrega em andamento.',tone:'success'},
 delivered:{label:'Entrega concluída',detail:'Conclusão confirmada pelo parceiro.',tone:'success'},
 attention:{label:'Entrega requer atenção',detail:'Confira a situação antes de solicitar outro entregador.',tone:'danger'},
 ready_for_requote:{label:'Busca encerrada',detail:'Disponível para nova cotação após confirmação.',tone:'warning'}
};
const providers={'99entrega':'99Entrega','uber-direct':'Uber Direct','ifood-shipping':'iFood Sob Demanda','lalamove':'Lalamove'};
const vehicles={moto:'Moto',car:'Carro',bike:'Bicicleta',van:'Van',utility:'Utilitário',truck:'Caminhão',walking:'A pé'};
const activeStates=new Set(['courier_on_way','courier_arrived','in_delivery']);
function safeText(value,max=100){return typeof value==='string'&&value.trim()&&value.length<=max&&!/[\u0000-\u001f\u007f]/.test(value)?value.trim():null}
function eta(value,now){return Number.isSafeInteger(value)&&value>now&&value-now<=86400000?Math.ceil((value-now)/60000):null}
// Backend must attest field-level permissions and the current assignment identity.
// Never forward arbitrary provider URLs, customer details, or dropoff codes.
export function partnerDeliveryDetails(snapshot,now=Date.now()){
 if(!snapshot||snapshot.verified!==true||!Object.hasOwn(providers,snapshot.provider)||!Object.hasOwn(states,snapshot.state))return null;
 const result={provider:providers[snapshot.provider],vehicle:Object.hasOwn(vehicles,snapshot.vehicle)?vehicles[snapshot.vehicle]:null};
 const d=snapshot.driver;
 if(!activeStates.has(snapshot.state)||!d||d.assignmentVerified!==true||!safeText(snapshot.assignmentId,128)||d.assignmentId!==snapshot.assignmentId)return result;
 result.name=safeText(d.name);
 result.plate=safeText(d.plate,20);
 result.vehicle=Object.hasOwn(vehicles,d.vehicle)?vehicles[d.vehicle]:result.vehicle;
 result.phone=d.contactAllowed===true&&typeof d.phone==='string'&&/^\+?[0-9 ()-]{7,24}$/.test(d.phone)?d.phone:null;
 result.pickupMinutes=snapshot.state==='courier_on_way'?eta(d.pickupEta,now):null;
 result.deliveryMinutes=eta(d.deliveryEta,now);
 result.pickupCode=['courier_on_way','courier_arrived'].includes(snapshot.state)&&d.pickupCodeAllowed===true&&typeof d.pickupCode==='string'&&/^[A-Za-z0-9-]{1,16}$/.test(d.pickupCode)?d.pickupCode:null;
 // Only opaque, server-issued media/tracking handles, not third-party URL passthrough.
 result.photoAvailable=d.photoAllowed===true&&d.photoAvailable===true;
 result.trackingAvailable=d.trackingAllowed===true&&d.trackingAvailable===true;
 return result;
}
// Progress is derived only from the verified partner state. Recovery states
// deliberately do not imply that a previous collection or cancellation occurred.
const milestones=['Busca','Aceite','Chegada à loja','Coleta','Entrega'];
const reached={searching:0,courier_on_way:1,courier_arrived:2,in_delivery:3,delivered:4};
const recoveryNotes={
 reassigning:'Aguarde a confirmação de outro entregador pelo parceiro. Não solicite uma segunda entrega.',
 checking:'A situação ainda não foi confirmada. Não despache novamente enquanto houver dúvida.',
 attention:'Confira o motivo com o parceiro. Cancelamento ou devolução não libera automaticamente outra entrega.',
 ready_for_requote:'A busca foi encerrada. Priorize os entregadores próprios e use a alocação existente somente após a liberação do sistema.'
};
export function partnerDeliveryProgress(state){
 if(!Object.hasOwn(reached,state))return null;
 const index=reached[state];
 return milestones.map((label,i)=>({label,status:i<index||state==='delivered'?'complete':i===index?'current':'pending'}));
}
const occurrenceViews={
 delivery_issue:{label:'Entrega não concluída ou encerrada',detail:'Consulte o parceiro para verificar o motivo e a situação do pacote.',note:'Se precisar de devolução, contrate diretamente com o parceiro, conforme o serviço disponível. O Pitacco não solicita nem cobra esse serviço.'},
 return_checking:{label:'Verificando devolução',detail:'Ainda não foi possível confirmar a rota de retorno.',note:'Confirme diretamente com o parceiro se há devolução contratada. Não solicite outro entregador.'},
 return_in_progress:{label:'Retornando à loja',detail:'O parceiro confirmou uma rota de devolução em andamento.',note:'Acompanhe o retorno já informado pelo parceiro. Não solicite outro entregador.'},
 return_reported:{label:'Devolução informada pelo parceiro',detail:'Confira se o pacote foi recebido fisicamente na loja.',note:'Confira o recebimento e eventuais cobranças diretamente com o parceiro. Não autoriza reenvio automático nem estorno.'}
};
export function partnerDeliveryCard(snapshot){
 if(!snapshot||snapshot.verified!==true||!Object.hasOwn(states,snapshot.state))return null;
 const occurrence=snapshot.state==='attention'&&Object.hasOwn(occurrenceViews,snapshot.occurrence)?occurrenceViews[snapshot.occurrence]:null;
 const current=occurrence?{...states[snapshot.state],label:occurrence.label,detail:occurrence.detail}:states[snapshot.state],overdue=snapshot.overdue===true&&['searching','reassigning','checking','ready_for_requote'].includes(snapshot.state);
 return {...current,progress:partnerDeliveryProgress(snapshot.state),recoveryNote:occurrence?.note??(Object.hasOwn(recoveryNotes,snapshot.state)?recoveryNotes[snapshot.state]:null),details:partnerDeliveryDetails(snapshot),channel:'order_card',overdue,waitLabel:overdue?'Tempo máximo de espera excedido':null,tone:overdue?'danger':current.tone};
}

// A native iFood test order uses the existing shipping manager. This is a UI
// filter only; the existing backend claim independently checks current state.
// Do not infer cancellation eligibility from the general order stage alone.
export function nativeIfoodCancelCandidate(order,delivery){
 return order?.source==='ifood'&&order?.receipt?.ifood_test===true&&order.status==='accepted'&&
  delivery?.order_id===order.id&&delivery.store_id===order.store_id&&delivery.status==='pendente'&&
  !delivery.courier_id&&!delivery.batch_id&&!delivery.collected_at&&
  ['SHIPPING_SUBMITTED','REQUEST_DRIVER_SUCCESS'].includes(delivery.external_delivery_status);
}
const cancellationMessages={
 awaiting_review:'Aguardando envio da solicitação de cancelamento.',
 sending:'Enviando solicitação de cancelamento.',
 cancellation_requested:'Cancelamento solicitado. Aguardando confirmação do parceiro.',
 uncertain:'Verificando cancelamento. Não solicite outro entregador.',
 cancellation_rejected:'Cancelamento recusado. Confira a entrega original.',
 cancellation_confirmed:'Cancelamento confirmado. Selecione um entregador próprio ou consulte parceiros.'
};
// No operational capability is inferred from a card state or from the provider.
export function partnerCancellationView(snapshot){
 if(snapshot?.verified!==true||!Object.hasOwn(providers,snapshot.provider)||!Object.hasOwn(states,snapshot.state))return null;
 const c=snapshot.cancellation;
 if(c?.verified!==true)return null;
 const beforePickup=['searching','courier_on_way','courier_arrived','reassigning'].includes(snapshot.state);
 const allowed=beforePickup&&c.available===true&&c.operational===true&&c.state==='available'&&
  (snapshot.provider!=='ifood-shipping'||c.shippingMode==='outside'||(c.shippingMode==='inside'&&snapshot.state==='searching'));
 if(allowed)return {canRequest:true,message:null,feeWarning:c.feeWarning===true};
 if(!Object.hasOwn(cancellationMessages,c.state))return null;
 if(c.state==='cancellation_confirmed'&&(c.allowNewDispatch!==true||snapshot.state!=='ready_for_requote'))return {canRequest:false,message:cancellationMessages.uncertain};
 return {canRequest:false,message:cancellationMessages[c.state]};
}
