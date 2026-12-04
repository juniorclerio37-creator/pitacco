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
export function partnerDeliveryCard(snapshot){
 if(!snapshot||snapshot.verified!==true||!Object.hasOwn(states,snapshot.state))return null;
 const current=states[snapshot.state],overdue=snapshot.overdue===true&&['searching','reassigning','checking','ready_for_requote'].includes(snapshot.state);
 return {...current,progress:partnerDeliveryProgress(snapshot.state),recoveryNote:Object.hasOwn(recoveryNotes,snapshot.state)?recoveryNotes[snapshot.state]:null,details:partnerDeliveryDetails(snapshot),channel:'order_card',overdue,waitLabel:overdue?'Tempo máximo de espera excedido':null,tone:overdue?'danger':current.tone};
}
