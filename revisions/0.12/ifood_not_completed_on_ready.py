"""Do not confuse kitchen-ready or iFood's external event with courier delivery.

Applied after every 0.12 overlay, shared by the Windows installer and merchant web.
"""
from pathlib import Path

p=Path('web/orderBoard.mjs'); s=p.read_text(encoding='utf-8')
old=""" if(order.preparation_status==='completed'||delivery?.status==='entregue')return 'completed';
 if(delivery?.status==='retirada'||order.receipt?.ifood_status==='DISPATCHED')return 'delivery';"""
new=""" if(delivery?.status==='entregue')return 'completed';
 if(delivery?.status==='retirada'||order.receipt?.ifood_status==='DISPATCHED')return 'delivery';
 // The provider may have closed its order independently of the courier's local proof.
 if(order.source==='ifood'&&order.receipt?.ifood_status==='CONCLUDED')return 'completed';
 // The historical sandbox order has a trusted external completion record and no local delivery.
 if(!delivery&&order.source==='99food'&&order.preparation_status==='completed'&&order.receipt?.environment==='sandbox'&&order.receipt?.provider_sandbox===true&&order.receipt?.is_test===true&&order.receipt?.test===true&&order.receipt?.logistics==='loja'&&order.receipt?.provider_status===600&&order.receipt?.provider_completion_evidence==='legacy_sandbox_official_read'&&order.receipt?.provider_external_completion_observed_at)return 'completed';
 // The kitchen finishing preparation MUST NOT mark a delivery as completed.
 if(order.preparation_status==='completed')return order.source==='proprio'&&order.receipt?.logistics==='retirada'?'completed':'ready';"""
assert s.count(old)==1,'Unexpected order board status mapping'
s=s.replace(old,new)
p.write_text(s,encoding='utf-8')

p=Path('web/Pedidos.jsx');s=p.read_text(encoding='utf-8')
old="const canAssign=(order,delivery)=>order.receipt?.logistics!=='retirada'&&order.status==='accepted'&&order.preparation_status==='ready'&&delivery?.logistics_provider==='loja'&&delivery.status==='pendente'&&!delivery.courier_id&&!shippingReserved(delivery);"
new="""const iFoodProviderClosed=order=>order?.source==='ifood'&&['CONCLUDED','CANCELLED'].includes(order?.receipt?.ifood_status);
const canAssign=(order,delivery)=>order.receipt?.logistics!=='retirada'&&order.status==='accepted'&&order.preparation_status==='ready'&&!iFoodProviderClosed(order)&&delivery?.logistics_provider==='loja'&&delivery.status==='pendente'&&!delivery.courier_id&&!shippingReserved(delivery);"""
assert s.count(old)==1,'Unexpected dispatch business condition'
s=s.replace(old,new)
old="{o.receipt?.ifood_manual_cancel==='requested'&&<span role=\"status\">Cancelamento solicitado ao iFood</span>}"
new=old+"""
     {iFoodProviderClosed(o)&&<span role="status">iFood encerrou o pedido. {delivery?.status==='entregue'?'Entrega registrada no Pitacco.':'A entrega local ainda não tem confirmação de conclusão. Não despache novamente.'}</span>}"""
assert s.count(old)==1,'Missing iFood status badges'
s=s.replace(old,new)
old="{stage(current)==='ready'&&currentDelivery?.courier_id&&<p"
new="""{iFoodProviderClosed(current)&&<p role="status" className="order-detail-note">Status do iFood: {current.receipt?.ifood_status==='CONCLUDED'?'Concluído pela plataforma':'Cancelado'}. {currentDelivery?.status==='entregue'?'Entrega finalizada no Pitacco.':'A confirmação do código no Pitacco é separada.'}</p>}
"""+old
assert s.count(old)==1,'Missing details status'
s=s.replace(old,new)
p.write_text(s,encoding='utf-8')

p=Path('web/Operations.jsx');s=p.read_text(encoding='utf-8')
old="<div className=\"logistics-state\"><small>Preparo: {o.preparation_status==='ready'?'pronto':o.preparation_status==='completed'?'concluído':o.status==='pending'?'aguardando aceite':'em preparo'}</small>"
new="""<div className="logistics-state"><small>Preparo: {o.preparation_status==='ready'?'pronto':o.preparation_status==='completed'?'finalizado (não significa entregue)':o.status==='pending'?'aguardando aceite':'em preparo'}</small>{o.source==='ifood'&&o.receipt?.ifood_status==='CONCLUDED'&&<small role="status">iFood encerrou o pedido (evento recebido). {deliveryRows.find(d=>d.order_id===o.id)?.status==='entregue'?'Entrega registrada.':'Entrega no Pitacco ainda sem conclusão validada.'}</small>}"""
assert s.count(old)==1,'Unexpected operations card layout'
s=s.replace(old,new)
p.write_text(s,encoding='utf-8')
p=Path('web/tests/orderBoard.test.mjs');s=p.read_text(encoding='utf-8')
old="assert.equal(orderStage({status:'accepted',preparation_status:'completed'}),'completed');"
new="assert.equal(orderStage({status:'accepted',preparation_status:'completed'}),'ready');"
assert s.count(old)==1,'Legacy kitchen completion test was changed'
s=s.replace(old,new)
s+="""

test('iFood ready never marks a delivery completed',()=>{
 const order={source:'ifood',status:'accepted',preparation_status:'ready',receipt:{ifood_status:'READY_TO_PICKUP'}};
 assert.equal(orderStage(order,{status:'pendente'}),'ready');
 assert.equal(orderStage({...order,preparation_status:'completed'},{status:'pendente'}),'ready');
 assert.equal(orderStage(order,{status:'retirada'}),'delivery');
 assert.equal(orderStage(order,{status:'entregue'}),'completed');
});

test('99Food historical official 600 without local delivery is completed, not ready',()=>{
 const receipt={environment:'sandbox',provider_sandbox:true,is_test:true,test:true,logistics:'loja',provider_status:600,provider_completion_evidence:'legacy_sandbox_official_read',provider_external_completion_observed_at:'2026-12-11T21:30:00Z'};
 const order={source:'99food',status:'accepted',preparation_status:'completed',receipt};
 assert.equal(orderStage(order,null),'completed');
 assert.equal(orderStage(order,undefined),'completed');
 assert.equal(orderStage(order,{status:'retirada'}),'delivery');
 assert.equal(orderStage(order,{status:'pendente'}),'ready');
 assert.equal(orderStage({...order,status:'cancelled'},null),'cancelled');
 assert.equal(orderStage({...order,receipt:{...receipt,provider_status:400}},null),'ready');
 assert.equal(orderStage({...order,receipt:{...receipt,provider_completion_evidence:null}},null),'ready');
 assert.equal(orderStage({...order,receipt:{...receipt,provider_sandbox:false}},null),'ready');
 assert.equal(orderStage({...order,preparation_status:'ready'},null),'ready');
});

test('own pickup completion ends the order after customer collects',()=>{
 const order={source:'proprio',status:'accepted',preparation_status:'completed',receipt:{logistics:'retirada'}};
 assert.equal(orderStage(order,null),'completed');
});

test('independent iFood CONCLUDED is distinct from a still active courier route',()=>{
 const order={source:'ifood',status:'accepted',preparation_status:'ready',receipt:{ifood_status:'CONCLUDED'}};
 assert.equal(orderStage(order,{status:'pendente'}),'completed');
 assert.equal(orderStage(order,{status:'retirada'}),'delivery');
});
"""
p.write_text(s,encoding='utf-8')
print('iFood ready/provider terminal/courier delivered statuses separated in Windows and portal')
