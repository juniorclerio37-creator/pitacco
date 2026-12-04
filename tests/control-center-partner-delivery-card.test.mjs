import {test} from 'node:test';
import assert from 'node:assert/strict';
import {partnerDeliveryCard,partnerDeliveryDetails,partnerDeliveryProgress,nativeIfoodCancelCandidate,partnerCancellationView} from '../revisions/0.12/web/partner-delivery-card.mjs';
const now=1716535425000;
const snapshot={verified:true,provider:'99entrega',state:'courier_on_way',vehicle:'moto',assignmentId:'fixture-assignment',driver:{assignmentVerified:true,assignmentId:'fixture-assignment',name:'Entregador Teste',plate:'ABC1D23',phone:'21900000000',contactAllowed:true,pickupEta:now+360000,deliveryEta:now+1200000,pickupCode:'0123',pickupCodeAllowed:true,dropoffCode:'private',photoAllowed:true,photoAvailable:true,trackingAllowed:true,trackingAvailable:true}};
test('authorized active courier exposes available fields and never dropoff codes',()=>{
 const d=partnerDeliveryDetails(snapshot,now);
 assert.equal(d.provider,'99Entrega');assert.equal(d.name,'Entregador Teste');assert.equal(d.vehicle,'Moto');assert.equal(d.pickupMinutes,6);assert.equal(d.deliveryMinutes,20);assert.equal(d.pickupCode,'0123');assert.equal(d.photoAvailable,true);assert.equal(d.trackingAvailable,true);
 assert.ok(!JSON.stringify(d).includes('private'));
});
test('stale, replaced and unverified assignments hide all courier identity and codes',()=>{
 for(const s of [{...snapshot,state:'reassigning'},{...snapshot,assignmentId:'new-assignment'},{...snapshot,driver:{...snapshot.driver,assignmentVerified:false}}]){
  const d=partnerDeliveryDetails(s,now);assert.equal(d.name,undefined);assert.equal(d.pickupCode,undefined);
 }
 assert.equal(partnerDeliveryCard({...snapshot,verified:false}),null);
});
test('missing and unauthorized fields remain absent or null; no arbitrary URL passthrough',()=>{
 const d=partnerDeliveryDetails({...snapshot,driver:{...snapshot.driver,contactAllowed:false,pickupCodeAllowed:false,photoAllowed:false,trackingAllowed:false,pickupEta:now-1,photoUrl:'https://untrusted.invalid',trackingUrl:'https://untrusted.invalid'}},now);
 assert.equal(d.phone,null);assert.equal(d.pickupCode,null);assert.equal(d.photoAvailable,false);assert.equal(d.trackingAvailable,false);assert.equal(d.pickupMinutes,null);assert.ok(!JSON.stringify(d).includes('untrusted'));
});
test('all four partners share the same visual state and no audible alert',()=>{
 for(const provider of ['99entrega','uber-direct','ifood-shipping','lalamove']){
  const view=partnerDeliveryCard({...snapshot,provider,state:'reassigning',overdue:true});assert.equal(view.channel,'order_card');assert.equal(view.tone,'danger');assert.equal(view.label,'Entregador desistiu');assert.equal(view.details.name,undefined);assert.equal(view.overdue,true);assert.equal(view.sound,undefined);
 }
});

test('verified normal progress distinguishes acceptance, arrival, collection and completion',()=>{
 const states=['searching','courier_on_way','courier_arrived','in_delivery','delivered'];
 for(const [index,state] of states.entries()){
  const view=partnerDeliveryCard({...snapshot,state});
  assert.equal(view.progress.length,5);assert.equal(view.recoveryNote,null);
  assert.deepEqual(view.progress.map(s=>s.status),states.map((_,i)=>i<index||state==='delivered'?'complete':i===index?'current':'pending'));
 }
});
test('ambiguous and recovery states never imply cancellation, collection or permission to dispatch',()=>{
 for(const state of ['reassigning','checking','attention','ready_for_requote']){
  const view=partnerDeliveryCard({...snapshot,state});assert.equal(view.progress,null);assert.ok(view.recoveryNote);assert.equal(view.details.name,undefined);assert.equal(view.details.pickupCode,undefined);
 }
 assert.match(partnerDeliveryCard({...snapshot,state:'ready_for_requote'}).recoveryNote,/entregadores próprios/);
 assert.equal(partnerDeliveryProgress('unknown'),null);assert.equal(partnerDeliveryProgress('__proto__'),null);
});

test('existing iFood test management link is limited to pre-assignment logistics',()=>{
 const order={id:'o',store_id:'s',source:'ifood',status:'accepted',receipt:{ifood_test:true}};
 const delivery={order_id:'o',store_id:'s',status:'pendente',external_delivery_status:'REQUEST_DRIVER_SUCCESS'};
 assert.equal(nativeIfoodCancelCandidate(order,delivery),true);
 for(const patch of [{external_delivery_status:'ASSIGN_DRIVER'},{external_delivery_status:'DELIVERY_IN_TRANSIT'},{external_delivery_status:'SHIPPING_UNCERTAIN'},{collected_at:'now'},{courier_id:'c'},{batch_id:'b'},{store_id:'other'}])assert.equal(nativeIfoodCancelCandidate(order,{...delivery,...patch}),false);
 assert.equal(nativeIfoodCancelCandidate({...order,receipt:{}},delivery),false);
});
test('partner cancellation card requires explicit operational permission and pre-pickup state',()=>{
 const cancellation={verified:true,available:true,operational:true,state:'available',feeWarning:true};
 assert.equal(partnerCancellationView(snapshot),null);
 assert.equal(partnerCancellationView({...snapshot,cancellation}).canRequest,true);
 for(const state of ['in_delivery','delivered','attention','ready_for_requote'])assert.equal(partnerCancellationView({...snapshot,state,cancellation}),null);
 assert.equal(partnerCancellationView({...snapshot,cancellation:{...cancellation,operational:false}}),null);
 assert.equal(partnerCancellationView({...snapshot,provider:'ifood-shipping',cancellation:{...cancellation,shippingMode:'inside'}}),null);
 assert.equal(partnerCancellationView({...snapshot,provider:'ifood-shipping',state:'searching',cancellation:{...cancellation,shippingMode:'inside'}}).canRequest,true);
});
test('card never announces reallocation solely from a cancellation response',()=>{
 const c={verified:true,state:'cancellation_confirmed'};
 assert.match(partnerCancellationView({...snapshot,cancellation:c}).message,/Verificando/);
 assert.match(partnerCancellationView({...snapshot,state:'ready_for_requote',cancellation:{...c,allowNewDispatch:true}}).message,/Selecione/);
});

test('return occurrence is distinct from customer delivery or cancellation',()=>{
 for(const [occurrence,label] of [['return_in_progress','Retornando à loja'],['return_reported','Devolução informada pelo parceiro'],['return_checking','Verificando devolução']]){
  const view=partnerDeliveryCard({...snapshot,state:'attention',occurrence});assert.equal(view.label,label);assert.equal(view.progress,null);assert.equal(view.details.name,undefined);
  assert.equal(partnerCancellationView({...snapshot,state:'attention',occurrence,cancellation:{verified:true,state:'available',available:true,operational:true}}),null);
 }
 assert.equal(partnerDeliveryCard({...snapshot,state:'courier_on_way',occurrence:'return_reported'}).label,'Entregador aceitou');
});

test('unresolved delivery directs the merchant to arrange return with the provider',()=>{
 const view=partnerDeliveryCard({...snapshot,state:'attention',occurrence:'delivery_issue'});
 assert.match(view.recoveryNote,/contrate diretamente com o parceiro/);
 assert.match(view.recoveryNote,/não solicita nem cobra/);
 assert.equal(view.progress,null);
});

test('return reported advises merchant to check external costs without implying payment',()=>{const view=partnerDeliveryCard({...snapshot,state:'attention',occurrence:'return_reported'});assert.match(view.recoveryNote,/cobranças diretamente com o parceiro/);assert.match(view.recoveryNote,/Não autoriza reenvio automático nem estorno/);});
