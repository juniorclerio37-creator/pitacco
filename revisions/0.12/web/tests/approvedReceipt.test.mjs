import test from 'node:test';
import assert from 'node:assert/strict';
import {approvedReceipt} from '../approvedReceipt.mjs';
const job={order_id:'542007',receipt:{store_name:'Acai do Linho',number:'542007',customer_name:'Cliente Teste',items:[{quantity:1,name:'Acai 770ml',options:[{quantity:2,name:'Leite em po'}]}],total:34.99,payment:'Dinheiro',change_for:50}};
test('cash on delivery shows change, repeated additions and approved footer',()=>{
 const s=approvedReceipt(job,80);
 assert.match(s,/2x Leite em po/);assert.match(s,/TROCO:\s+R\$\s?15,01/);
 assert.match(s,/COBRAR NA ENTREGA/);assert.doesNotMatch(s,/Previsao de entrega/);
 assert.match(s,/Impresso por Pitacco/);
});
test('confirmed payment never requests collection or change',()=>{
 const s=approvedReceipt({...job,receipt:{...job.receipt,payment_confirmed:true}},58);
 assert.match(s,/NAO COBRAR NA ENTREGA/);assert.doesNotMatch(s,/\*\*\* COBRAR NA ENTREGA \*\*\*/);
 assert.doesNotMatch(s,/TROCO:/);
});
test('unconfirmed pix is not marked paid',()=>{
 const s=approvedReceipt({...job,receipt:{...job.receipt,payment:'Pix',change_for:null}},80);
 assert.match(s,/PAGAMENTO A CONFERIR/);assert.doesNotMatch(s,/PAGO ONLINE/);
});


test('99Food original order, contact, locator, address and card-on-delivery amount',()=>{
 const s=approvedReceipt({receipt:{store_name:'Açaí do Linho',source:'99food',display_number:'R-100',external_order_number:'542012',
  localizer:'K8Q2',customer_name:'Ana',customer_phone:'(21) 90000-0000',
  delivery_address:{street:'Rua das Flores',number:'18',neighborhood:'Centro',city:'Nova Iguaçu',state:'RJ'},
  items:[{name:'Açaí 770ml',quantity:1,total:21.05}],total:21.05,payment_method:'Crédito na entrega',payment_on_delivery:true}},80);
 assert.match(s,/99Food Nº 542012/);
 assert.match(s,/Localizador: K8Q2/);
 assert.match(s,/Telefone: \(21\) 90000-0000/);
 assert.match(s,/Endereco: Rua das Flores, 18/);
 assert.match(s,/COBRAR NA ENTREGA/);
 assert.match(s,/Valor a cobrar:.*21,05/);
 assert.match(s,/Forma de pagamento: Crédito na entrega/);
 assert.doesNotMatch(s,/PAGO ONLINE/);
});
test('iFood, own storefront and Keeta show source-prefixed order numbers',()=>{
 for(const [source,number,expected] of [['ifood','45678','iFood Nº 45678'],['cardapio','D-52','Loja Nº D-52'],['keeta','K-88','Keeta Nº K-88']]){
  const s=approvedReceipt({receipt:{source,display_number:number,items:[],total:10,payment_method:'Cartão',payment_status:'paid'}},58);
  assert.match(s,new RegExp(expected));
  assert.ok(s.split('\n').every(line=>line.length<=30));
 }
});
test('cash on delivery identifies collectible value, cash tender and change',()=>{
 const s=approvedReceipt({receipt:{source:'proprio',display_number:'D-85',items:[],total:21.05,payment_method:'dinheiro',change_for:30}},80);
 assert.match(s,/Loja Nº D-85/);
 assert.match(s,/Valor a cobrar:.*21,05/);
 assert.match(s,/Troco para:.*30,00/);
 assert.match(s,/TROCO:.*8,95/);
});
test('unverified card payments never claim paid or auto-collect',()=>{
 const s=approvedReceipt({receipt:{source:'ifood',display_number:'123',items:[],total:22,payment_method:'Cartão',payment_status:'pending'}},80);
 assert.match(s,/PAGAMENTO A CONFERIR/);
 assert.doesNotMatch(s,/PAGO ONLINE/);
});
test('confirmed payment never generates collect instruction even for cash',()=>{
 const s=approvedReceipt({receipt:{source:'99food',display_number:'888',items:[],total:22,payment_method:'Dinheiro',payment_confirmed:true,change_for:30}},80);
 assert.match(s,/NAO COBRAR NA ENTREGA/);
 assert.doesNotMatch(s,/Troco para/);
 assert.doesNotMatch(s,/Valor a cobrar/);
});

test('print PAGO ONLINE only for verified online payments',()=>{
 const base={source:'99food',display_number:'542012',items:[],total:27,payment_method:'Crédito',payment_confirmed:true};
 const regular=approvedReceipt({receipt:base},80);
 assert.match(regular,/PEDIDO PAGO/);
 assert.doesNotMatch(regular,/PAGO ONLINE/);
 const online=approvedReceipt({receipt:{...base,payment_online:true}},80);
 assert.match(online,/PAGO ONLINE/);
 assert.match(online,/NAO COBRAR NA ENTREGA/);
});

test('pizza receipt identifies size, portions, dough and crust and total on both paper sizes',()=>{
 const job={receipt:{source:'proprio',items:[{name:'Pizza',quantity:2,unit_total:59.95,modifiers:[{group:'Tamanho',name:'Grande',price:5.05},{group:'Sabor',name:'Calabresa',numerator:1,denominator:2,price:0},{group:'Sabor',name:'Frango',numerator:1,denominator:2,price:0},{group:'Borda',name:'Catupiry',price:5},{group:'Massa',name:'Fina',price:0}]}],total:119.90,payment:'Pix'}};
 for(const width of [58,80]){const s=approvedReceipt(job,width);assert.match(s,/Tamanho: Grande/);assert.match(s,/Sabor 1\/2: Calabresa/);assert.match(s,/Sabor 1\/2: Frango/);assert.match(s,/Borda: Catupiry/);assert.match(s,/Massa: Fina/);assert.match(s,/2 x Pizza.*119,90/);assert.ok(s.split('\n').every(line=>line.length<=(width===58?30:44)));}
});

test('combo prints every component and nested pizza flavor fraction without charging twice',()=>{
 const receipt={source:'proprio',items:[{name:'Combo pizza + bebida',quantity:2,unit_total:59.90,modifiers:[{group:'Combo',name:'Pizza Grande',quantity:1,options:[{group:'Tamanho',name:'Grande'},{group:'Sabor',name:'Calabresa',numerator:1,denominator:2},{group:'Sabor',name:'Frango',numerator:1,denominator:2}]},{group:'Combo',name:'Refrigerante',quantity:1,options:[]}]}],total:119.80,payment:'Pix'};
 for(const width of [58,80]){const s=approvedReceipt({receipt},width);assert.match(s,/1x Pizza Grande/);assert.match(s,/Sabor 1\/2: Calabresa/);assert.match(s,/Sabor 1\/2: Frango/);assert.match(s,/1x Refrigerante/);assert.match(s,/119,80/);assert.ok(s.split('\n').every(line=>line.length<=(width===58?30:44)));}
});

test('iFood phone and localizer print on both paper widths and expired contact is omitted',()=>{
 for(const width of [58,80]){
 const job={receipt:{source:'ifood',display_number:'5392',customer:{name:'Cliente',phone:{number:'08001234567',localizer:'123456',localizerExpiration:'2099-01-01T00:00:00Z'}},items:[]}};
 const text=approvedReceipt(job,width);assert.match(text,/Telefone: 08001234567/);assert.match(text,/Localizador: 123456/);assert.doesNotMatch(text,/\[object Object\]/);
 job.receipt.customer.phone.localizerExpiration='2000-01-01T00:00:00Z';assert.doesNotMatch(approvedReceipt(job,width),/08001234567|123456/);
 }
});

test('voucher collection prints actual brand and machine reminder without altering receipt width',()=>{
 for(const width of [58,80])for(const [method,brand] of [['voucher_alelo','Alelo'],['voucher_vr','VR'],['voucher_pluxee','Pluxee'],['voucher_ticket','Ticket'],['voucher_sodexo','Sodexo']]){
 const r={source:'proprio',items:[],total:42.9,payment_method:method};
 const printed=approvedReceipt({receipt:r},width);
 assert.match(printed,new RegExp('Voucher\\s+'+brand));assert.match(printed,/COBRAR NA ENTREGA/);assert.match(printed,/LEVAR MAQUININHA/);assert.doesNotMatch(printed,/PAGAMENTO A CONFERIR|ATENÇÃO, ENTREGADOR/);
 assert.ok(printed.split('\n').every(line=>line.length<=(width===58?30:44)));
 const paid=approvedReceipt({receipt:{...r,payment_confirmed:true}},width);assert.match(paid,/NAO COBRAR NA ENTREGA/);assert.doesNotMatch(paid,/LEVAR MAQUININHA/);
 }
 const offline=approvedReceipt({receipt:{source:'ifood',items:[],total:42.9,payment_method:'Voucher — VR',payment_on_delivery:true,amount_to_collect:17.5}},80);
 assert.match(offline,/Voucher VR/);assert.match(offline,/Valor a cobrar:.*17,50/);assert.match(offline,/LEVAR MAQUININHA/);
 const unknown=approvedReceipt({receipt:{source:'ifood',items:[],total:42.9,payment_method:'Voucher — VR',payment_status:'pending'}},80);
 assert.match(unknown,/PAGAMENTO A CONFERIR/);assert.doesNotMatch(unknown,/LEVAR MAQUININHA/);
});

test('counter and pickup receipts never instruct courier collection; only confirmed receipts show paid',()=>{
 for(const width of [58,80])for(const mode of [{sale_mode:'balcao'},{fulfillment_type:'retirada'},{source:'balcao'},{order_type:'TAKEOUT'},{channel:'Balcão'}]){
  const r={...mode,items:[],total:42.9,payment_method:'voucher_alelo',payment_on_delivery:true};
  const paid=approvedReceipt({receipt:{...r,payment_confirmed:true}},width);
  assert.match(paid,/PEDIDO PAGO/);assert.match(paid,/Voucher\s+Alelo/);assert.doesNotMatch(paid,/LEVAR MAQUININHA|Valor a cobrar:/);
  const unknown=approvedReceipt({receipt:r},width);
  assert.match(unknown,/PAGAMENTO A CONFERIR/);assert.doesNotMatch(unknown,/LEVAR MAQUININHA|COBRAR NA ENTREGA|PEDIDO PAGO/);
 }
});

test('paid counter receipt retains selected payment method without delivery instruction',()=>{
 for(const width of [58,80]){
 const s=approvedReceipt({receipt:{source:'balcao',sale_mode:'balcao',payment_method:'voucher_alelo',payment_status:'paid',total:42.9,items:[]}},width);
 assert.match(s,/Voucher\s+Alelo/);assert.match(s,/PEDIDO PAGO/);assert.doesNotMatch(s,/LEVAR MAQUININHA|NAO COBRAR NA ENTREGA/);
 }
});

test('optional delivery responsibility alert is restricted to merchant logistics and never kitchen',()=>{
 for(const width of [58,80]){
  const opts={highlightStoreDelivery:true};
  const receipt={source:'ifood',logistics:'loja',items:[],total:10};
  const printed=approvedReceipt({receipt},width,opts);
  assert.match(printed,/ENTREGA PELA LOJA/);
  assert.ok(printed.split('\n').every(line=>line.length<=(width===58?30:44)));
  assert.doesNotMatch(approvedReceipt({receipt},width,{}),/ENTREGA PELA LOJA/);
  for(const change of [{logistics:'marketplace'},{logistics:'retirada'},{logistics:null},{merchant_sale_mode:'mesa'},{source:'balcao'},{order_type:'TAKEOUT'},{logistics_provider:'marketplace'}]){
   assert.doesNotMatch(approvedReceipt({receipt:{...receipt,...change}},width,opts),/ENTREGA PELA LOJA/);
  }
  assert.doesNotMatch(approvedReceipt({sector:'pitacco_cozinha',receipt},width,opts),/ENTREGA PELA LOJA/);
  assert.match(approvedReceipt({receipt:{...receipt,source:'proprio'}},width,opts),/ENTREGA PELA LOJA/);
 }
});

test('native 99Food prints calculated basis without fabricating unknown customer total',()=>{
 const s=approvedReceipt({receipt:{source:'99food',environment:'production',logistics:'marketplace',
  display_number:'22',items:[{name:'Produto',quantity:1,total:39.90}],
  subtotal:39.90,discount:19.95,delivery_fee_discount:4.99,provider_store_charged_delivery:4.99,
  provider_merchant_rule_basis_kind:'products_minus_item_and_delivery_discounts_minus_store_freight',
  provider_merchant_rule_basis:9.97,provider_customer_total_unknown:true,total:null,
  payment:'PIX',payment_status:'paid',payment_online:true,payment_on_delivery:false,collect_on_delivery:false,
  amount_to_collect:0}},80);
 assert.match(s,/BASE CALCULADA:.*9,97/);
 assert.match(s,/Total cliente: nao informado/);
 assert.match(s,/NAO COBRAR NA ENTREGA/);
 assert.doesNotMatch(s,/^TOTAL:\s+R\$\s?0,00/m);
});

import {marketplaceReceiptIdentity} from '../approvedReceipt.mjs';
test('multi-shop header uses saved brand, never current primary brand or contact',()=>{
 const opts={storeName:'Marca Principal',whatsapp:'000000000',showWhatsapp:true,logoImage:{primary:true}};
 for(const width of [58,80])for(const provider of ['ifood','99food']){
  const receipt={source:provider,store_name:'Marca Principal',marketplace_connection_id:'secondary',marketplace_identity:{connection_id:'secondary',provider,name:'Marca Secundaria',logo_revision:'v1'},items:[]};
  const job={receipt};
  assert.match(approvedReceipt(job,width,opts),/Marca Secundaria/);
  assert.doesNotMatch(approvedReceipt(job,width,opts),/Marca Principal|000000000/);
  assert.equal(marketplaceReceiptIdentity(job,opts).logoImage,null);
  const historical={...opts,marketplaceLogo:{connectionId:'secondary',revision:'v1',image:{historical:true}}};
  assert.deepEqual(marketplaceReceiptIdentity(job,historical).logoImage,{historical:true});
  for(const wrong of [{connectionId:'primary',revision:'v1',image:{}},{connectionId:'secondary',revision:'v2',image:{}}]){
   assert.equal(marketplaceReceiptIdentity(job,{...opts,marketplaceLogo:wrong}).logoImage,null);
  }
  const wrongJob={receipt:{...receipt,marketplace_identity:{...receipt.marketplace_identity,connection_id:'other'}}};
  assert.doesNotMatch(approvedReceipt(wrongJob,width,opts),/Marca Principal|Marca Secundaria|000000000/);
  assert.match(approvedReceipt({receipt:{source:provider,items:[]}},width,opts),/Marca Principal/);
 }
});
