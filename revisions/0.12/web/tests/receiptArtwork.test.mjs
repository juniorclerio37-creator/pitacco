import {receiptTestJob} from '../receiptTestSample.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import {receiptPayment,receiptFontSize,renderReceiptCanvas,rasterReceipt} from '../receiptArtwork.mjs';
const receipt={source:'99food',external_order_number:'542012',store_name:'Loja Teste',customer_name:'Cliente fictício',total:21.05,payment_method:'Dinheiro',change_for:30,items:[{name:'Produto comprido com descrição que precisa quebrar sem cortar o valor',quantity:1,total:19.95,modifiers:[{name:'Complemento muito longo',quantity:2}]}]};
test('three real amounts, integer cents and legacy cash',()=>{assert.deepEqual(receiptPayment(receipt),{state:'collect',method:'Dinheiro',total:2105,due:2105,given:3000,change:895,invalidChange:false});assert.equal(receiptPayment({...receipt,change_for:undefined,notes:'Troco para: R$ 30'}).change,895);assert.equal(receiptPayment({...receipt,change_for:10}).invalidChange,true)});
test('paid or fiado never requests collection',()=>{assert.equal(receiptPayment({...receipt,payment_confirmed:true}).state,'paid');assert.equal(receiptPayment({...receipt,payment_method:'fiado'}).state,'no_collect');assert.equal(receiptPayment({...receipt,payment_method:'Pix'}).state,'unknown')});
function fake(){const log=[];const ctx={font:'',measureText(s){return {width:s.length*Number(this.font.match(/\d+px/)?.[0].slice(0,-2)||25)*.53}},fillText(s,x,y){log.push({s,x,y,font:this.font,align:this.textAlign})},fillRect(){},beginPath(){},roundRect(){},fill(){},stroke(){},save(){},translate(){},scale(){},arc(){},moveTo(){},lineTo(){},quadraticCurveTo(){},bezierCurveTo(){},closePath(){},restore(){},getImageData(x,y,w,h){return {data:new Uint8ClampedArray(w*h*4).fill(255)}}};return {width:0,height:0,log,getContext:()=>ctx}}
test('58 and 80mm, all sizes, wrapping and payment details',()=>{for(const width of [58,80]){const sizes=['small','medium','large'].map(fontSize=>renderReceiptCanvas({receipt},width,{fontSize},fake));assert.equal(sizes[0].width,width===58?384:576);assert.ok(sizes[2].height>sizes[1].height&&sizes[1].height>sizes[0].height);for(const s of sizes){const text=s.log.map(x=>x.s).join(' ');assert.match(text,/542012/);assert.match(text,/21,05/);assert.match(text,/30,00/);assert.match(text,/8,95/);assert.ok(s.log.every(x=>x.x>=0&&x.x<=s.width));}assert.match(rasterReceipt({receipt},width,{fontSize:'small'},fake),/^PITACCO_RASTER_V1:/)}assert.equal(receiptFontSize('invalid'),'medium')});

test('platform identification is optional without hiding the real platform and order number',()=>{
 for(const [source,label] of [['99food','99Food'],['ifood','iFood'],['proprio','Loja'],['cardapio','Loja'],['balcao','Loja'],['keeta','Keeta']]){
  const job={receipt:{...receipt,source,display_number:'542012'}};
  const withIcon=renderReceiptCanvas(job,58,{platformIcon:true},fake);
  const noIcon=renderReceiptCanvas(job,58,{platformIcon:false},fake);
  for(const image of [withIcon,noIcon]){const text=image.log.map(x=>x.s).join(' ');assert.ok(text.includes(label));assert.ok(text.includes('542012'));}
 }
});

test('menu QR stays scannable without printing its URL on 58 or 80mm paper',()=>{
 const menuUrl='https://pitacco.com.br/loja-teste';
 for(const width of [58,80]){
  let dots=0;
  const canvas=renderReceiptCanvas({receipt},width,{menuQr:true,menuUrl},()=>{const c=fake(),ctx=c.getContext('2d');ctx.fillRect=(x,y,w,h)=>{if(w===6&&h===6)dots++};return c});
  const printed=canvas.log.map(x=>x.s).join(' ');
  assert.ok(dots>100,'QR modules must still be drawn');
  assert.match(printed,/PEÇA PELO NOSSO CARDÁPIO/);
  assert.doesNotMatch(printed,/https:\/\/|pitacco\.com\.br|loja-teste/i);
  const without=renderReceiptCanvas({receipt},width,{menuQr:false,menuUrl},fake);
  assert.ok(canvas.height>without.height);
 }
});

test('physical sample uses real receipt artwork, unmistakable test marker and saved presentation settings',()=>{
 for(const width of [58,80]){
  const job=receiptTestJob('proprio',new Date('2026-11-25T12:00:00Z'));
  const canvas=renderReceiptCanvas(job,width,{storeName:'Minha Loja',menuQr:true,menuUrl:'https://pitacco.com.br/loja-teste',fontSize:'small'},fake);
  const text=canvas.log.map(x=>x.s).join(' ');
  assert.match(text,/TESTE DE IMPRESSÃO/);assert.match(text,/SEM VALIDADE/);assert.match(text,/MINHA LOJA/);assert.match(text,/542012/);assert.match(text,/TROCO/);assert.match(text,/PEÇA PELO NOSSO CARDÁPIO/);assert.doesNotMatch(text,/https:\/\//);
 }
});

test('thermal artwork prints valid iFood contact and excludes expired contact',()=>{
 for(const width of [58,80]){
 const job={receipt:{source:'ifood',display_number:'5392',customer:'Cliente',phone:'08001234567',localizer:'123456',phone_localizer_expiration:'2099-01-01T00:00:00Z',items:[]}};
 const text=renderReceiptCanvas(job,width,{},fake).log.map(x=>x.s).join(' ');assert.match(text,/08001234567/);assert.match(text,/123456/);
 job.receipt.phone_localizer_expiration='2000-01-01T00:00:00Z';assert.doesNotMatch(renderReceiptCanvas(job,width,{},fake).log.map(x=>x.s).join(' '),/08001234567|123456/);
 }
});

test('voucher and card use original collection artwork with machine reminder, no extra header',()=>{
 for(const width of [58,80])for(const [method,brand] of [['voucher_alelo','Alelo'],['voucher_vr','VR'],['voucher_pluxee','Pluxee'],['voucher_ticket','Ticket'],['voucher_sodexo','Sodexo']]){
 const r={...receipt,source:'proprio',payment_method:method,change_for:null,total:42.9};
 assert.equal(receiptPayment(r).state,'collect');
 assert.equal(receiptPayment(r).method,'Voucher '+brand);
 const printed=renderReceiptCanvas({receipt:r},width,{},fake).log.map(x=>x.s).join(' ');
 assert.match(printed,new RegExp('Voucher '+brand));assert.match(printed,/COBRAR NA ENTREGA/);assert.match(printed,/LEVAR MAQUININHA/);assert.doesNotMatch(printed,/PAGAMENTO A CONFERIR|ATENÇÃO, ENTREGADOR/);
 const paid=renderReceiptCanvas({receipt:{...r,payment_status:'paid'}},width,{},fake).log.map(x=>x.s).join(' ');assert.match(paid,/NÃO COBRAR NA ENTREGA/);assert.doesNotMatch(paid,/LEVAR MAQUININHA/);
 }
 const offline={...receipt,source:'ifood',payment_method:'Voucher — VR',payment_on_delivery:true,amount_to_collect:17.5,change_for:null};
 assert.equal(receiptPayment(offline).due,1750);assert.equal(receiptPayment(offline).method,'Voucher VR');
 const card=renderReceiptCanvas({receipt:{...receipt,payment_method:'Crédito na entrega',payment_on_delivery:true}},58,{},fake).log.map(x=>x.s).join(' ');assert.match(card,/LEVAR MAQUININHA/);
});

test('counter and pickup payment never add a machine reminder or collection instruction',()=>{
 for(const width of [58,80])for(const mode of [{sale_mode:'balcao'},{fulfillment_type:'retirada'},{source:'balcao'},{order_type:'TAKEOUT'},{channel:'Balcão'}])for(const method of ['voucher_alelo','cartao_credito','dinheiro']){
  const r={items:[],total:42.9,payment_method:method,payment_on_delivery:true,...mode};
  const paid={...r,payment_status:'paid'};
  assert.equal(receiptPayment(paid).state,'paid');
  const printed=renderReceiptCanvas({receipt:paid},width,{},fake).log.map(x=>x.s).join(' ');
  assert.match(printed,/PEDIDO PAGO/);assert.doesNotMatch(printed,/LEVAR MAQUININHA|Valor a cobrar:/);
  assert.equal(receiptPayment(r).state,'unknown');
  const unknown=renderReceiptCanvas({receipt:r},width,{},fake).log.map(x=>x.s).join(' ');
  assert.doesNotMatch(unknown,/LEVAR MAQUININHA|COBRAR NA ENTREGA|PEDIDO PAGO/);
 }
});

test('kitchen artwork never renders regular receipt data even with logo and QR enabled',()=>{
 for(const width of [58,80]){
 const r={...receipt,source:'proprio',payment_method:'voucher_alelo',address:'ENDERECO_PRIVADO',notes:'Troco para: R$ 50',items:[{name:'Açaí',quantity:2,modifiers:[{name:'Banana',quantity:1,price:5}],notes:'Sem granola'}]};
 const out=renderReceiptCanvas({sector:'pitacco_cozinha',receipt:r},width,{menuQr:true,menuUrl:'https://pitacco.com.br/loja',printLogo:true},fake).log.map(x=>x.s).join(' ');
 assert.match(out,/COZINHA/);assert.match(out,/2x Açaí/);assert.match(out,/1x Banana/);assert.match(out,/Sem granola/);
 assert.doesNotMatch(out,/R\$|Voucher|Cliente|ENTREGA|PAGAMENTO|CARDÁPIO|ENDERECO_PRIVADO|Troco/);
 const counter=renderReceiptCanvas({receipt:{...r,sale_mode:'balcao',payment_status:'paid'}},width,{},fake).log.map(x=>x.s).join(' ');
 assert.match(counter,/Voucher Alelo/);assert.match(counter,/PEDIDO PAGO/);assert.doesNotMatch(counter,/LEVAR MAQUININHA|NÃO COBRAR NA ENTREGA/);
 }
});

test('receipt artwork emphasizes store delivery only when enabled, including iFood',()=>{
 for(const width of [58,80]){
  const r={...receipt,source:'ifood',logistics:'loja'};
  const opts={highlightStoreDelivery:true};
  const text=(r,options=opts,sector)=>renderReceiptCanvas({receipt:r,sector},width,options,fake).log.map(x=>x.s).join(' ');
  assert.match(text(r),/ENTREGA PELA LOJA/);
  assert.match(text(r),/ATENÇÃO!/);
  assert.doesNotMatch(text(r,{}),/ENTREGA PELA LOJA/);
  for(const change of [{logistics:'marketplace'},{logistics:'retirada'},{logistics:null},{source:'balcao'},{merchant_sale_mode:'mesa'},{logistics_provider:'marketplace'}])assert.doesNotMatch(text({...r,...change}),/ENTREGA PELA LOJA/);
  assert.doesNotMatch(text(r,opts,'pitacco_cozinha'),/ENTREGA PELA LOJA/);
 }
});

test('multishop raster header preserves origin and suppresses unrelated primary contact and menu QR',()=>{
 for(const width of [58,80])for(const provider of ['ifood','99food']){
  const job={receipt:{source:provider,marketplace_connection_id:'secondary',marketplace_identity:{connection_id:'secondary',provider,name:'Marca Secundaria',logo_revision:'v1'},store_tagline:'Slogan Principal',store_phone:'000000000',items:[]}};
  const opts={storeName:'Marca Principal',whatsapp:'000000000',printLogo:true,logoImage:{width:100,height:100},menuQr:true,menuUrl:'https://pitacco.com.br/loja'};
  const text=renderReceiptCanvas(job,width,opts,fake).log.map(x=>x.s).join(' ');
  assert.match(text,/MARCA SECUNDARIA/);assert.doesNotMatch(text,/MARCA PRINCIPAL|Slogan Principal|000000000/);
  const invalid={receipt:{...job.receipt,marketplace_identity:{...job.receipt.marketplace_identity,provider:'wrong'}}};
  const noBrand=renderReceiptCanvas(invalid,width,opts,fake).log.map(x=>x.s).join(' ');
  assert.doesNotMatch(noBrand,/MARCA PRINCIPAL|MARCA SECUNDARIA|000000000/);
 }
});
