import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('only a tracked digital menu checkout may use the audited no-PIN path',()=>{
 const migration=read('supabase/migrations/20261205215000_no_code_digital_checkout_only.sql');
 const courier=read('entregador/painel.html');
 const base=read('supabase/migrations/20261205213000_own_courier_delivery_without_code.sql');
 assert.match(migration,/public\.public_checkouts checkout/);
 assert.match(migration,/checkout\.order_id=purchase\.id/);
 assert.match(migration,/pitacco_driver_cardapio_no_code_eligible/);
 assert.match(migration,/revoke all on function public\.pitacco_driver_cardapio_no_code_eligible/);
 assert.match(courier,/pitacco_driver_cardapio_no_code_eligible/);
 assert.match(courier,/onCompleteWithoutCode:digitalNoCodeAllowed\?/);
 assert.match(base,/purchase\.source<>'proprio'/);
});
test('marketplaces require official confirmation; no 99Food synthetic completion',()=>{
 const courier=read('entregador/painel.html');
 const modal=read('entregador/delivery-confirmation.mjs');
 const ifood=read('supabase/functions/ifood-orders/handler.mjs');
 const webhook=read('supabase/functions/pitacco-99food-webhook/index.ts');
 assert.match(courier,/reconcileIfoodConfirmation/);
 assert.match(modal,/99Food ainda não liberou a validação oficial/);
 assert.match(modal,/Never post the same PIN again/);
 assert.match(ifood,/verifyDeliveryCode/);
 assert.match(ifood,/verification\?\.valid===true/);
 assert.match(webhook,/disabled_pending_provider_authentication/);
});
