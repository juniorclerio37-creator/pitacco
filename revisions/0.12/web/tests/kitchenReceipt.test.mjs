import test from 'node:test';
import assert from 'node:assert/strict';
import {kitchenReceiptText,KITCHEN_SECTOR} from '../kitchenReceipt.mjs';
import {approvedReceipt} from '../approvedReceipt.mjs';
const job={sector:KITCHEN_SECTOR,receipt:{display_number:'4587',customer_name:'CLIENTE_PRIVADO',address:'ENDERECO_PRIVADO',phone:'123456789',payment_method:'Voucher Alelo',total:42.9,notes:'Troco para: R$ 50',delivery_fee:5,items:[{quantity:2,name:'Açaí 500 ml',price:17,modifiers:[{quantity:2,name:'Leite em pó',price:1},{name:'Pizza',options:[{group:'Sabor',numerator:1,denominator:2,name:'Calabresa'}]}],notes:'Sem granola'}],preparation_notes:'Preparar sem açúcar'}};
test('kitchen receipt includes preparation only at either paper width',()=>{
 for(const width of [58,80]){
  const text=kitchenReceiptText(job,width);
  for(const word of ['COZINHA','4587','2x Açaí 500 ml','2x Leite em pó','Sabor 1/2: Calabresa','Sem granola','Preparar sem açúcar'])assert.ok(text.includes(word),word);
  assert.doesNotMatch(text,/CLIENTE_PRIVADO|ENDERECO_PRIVADO|123456789|Voucher|Alelo|R\$|Troco|ENTREGA|PAGAMENTO|TOTAL|42,90/);
  assert.ok(text.split('\n').every(x=>x.length<=(width===58?30:44)));
  assert.equal(approvedReceipt(job,width),text);
  assert.match(approvedReceipt({...job,sector:'balcao'},width),/Voucher\s+Alelo/);
 }
});
