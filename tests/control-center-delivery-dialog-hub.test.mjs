import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=name=>readFileSync(new URL('../revisions/0.12/web/'+name,import.meta.url),'utf8');
const board=read('Pedidos.jsx'),dialog=read('DeliveryDialog.jsx'),preview=read('PartnerQuotePreview.jsx');
test('existing card action opens the original allocation flow; only that dialog mounts the hub',()=>{
 assert.match(board,/onClick=\{\(\)=>onAssign\(o\)\}/);
 assert.doesNotMatch(board,/<PartnerQuotePreview\b/);
 assert.equal((dialog.match(/<PartnerQuotePreview\b/g)||[]).length,1);
 assert.match(dialog,/const hubEligible=mayAssign&&dispatchOnly&&order.source==='proprio'&&order.channel==='Delivery próprio'/);
 assert.ok(dialog.indexOf('Entregadores próprios')<dialog.indexOf('<PartnerQuotePreview'));
});
test('own dispatch and external quote selection are mutually exclusive',()=>{
 assert.match(dialog,/setSelectedPartner\(id\);if\(id\)\{setSelected\(''\);setConfirm\(false\)\}/);
 assert.match(dialog,/setSelectedPartner\(null\);setSelected\(id\);setConfirm\(false\)/);
 assert.match(dialog,/if\(actionLock.current\|\|shippingBusy\|\|busy\|\|\(!fromSelection&&selectedPartner\)\)return/);
 assert.match(dialog,/disabled=\{busy\|\|shippingBusy\|\|!!selectedPartner\|\|!choice/);
 assert.match(dialog,/Confirmar entregador próprio/);
 assert.match(preview,/const selected=selectedQuoteId/);
 assert.doesNotMatch(preview,/onAssignOwn|assign_order_courier/);
});
test('preview failure permits an explicit retry without dispatching or charging',()=>{
 assert.match(preview,/Verificar novamente/);
 assert.match(preview,/client.functions.invoke\('integration-delivery-merchant-quote'/);
 assert.match(preview,/pitacco_merchant_delivery_quote_preview/);
 assert.doesNotMatch(preview,/pitacco_delivery_hub_reserve|createDelivery|dispatchMerchant/);
});

test('free own courier selection commits once and closes only after assignment; grouped routes retain confirmation',()=>{
 assert.match(dialog,/if\(!next.jobs.length\)void assign\(id,false,true\)/);
 assert.match(dialog,/if\(next.jobs.length&&!confirmed\)throw Error/);
 assert.match(dialog,/assigned=true;[\s\S]*?try\{await onUpdate\?\.\(\)\}finally\{onClose\?\.\(\)\}/);
 assert.match(dialog,/if\(!assigned\)setError/);
});
