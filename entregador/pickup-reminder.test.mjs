import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {pickupReminderType,pickupEquipmentReminderType,voucherLabel,voucherMethod} from "./pickup-reminder.mjs";
const html=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
const css=readFileSync(new URL("./painel.css",import.meta.url),"utf8");
const moduleCode=readFileSync(new URL("./pickup-reminder.mjs",import.meta.url),"utf8");
test("apenas cobranças na entrega em dinheiro, cartão ou voucher mostram o pop-up",()=>{
 assert.equal(pickupReminderType({state:"collect",method:"Dinheiro"}),"cash");
 assert.equal(pickupReminderType({state:"collect",method:"Cartão na entrega"}),"card");
 assert.equal(pickupReminderType({state:"collect",method:"Cartão de crédito"}),"card");
 for(const method of ["VOUCHER","voucher na entrega","voucher_on_delivery","vaucher","Vale-alimentação","Vale refeição","vale_refeicao","meal_voucher","food_voucher"]){
  assert.equal(pickupReminderType({state:"collect",method}),"card",method);
  assert.equal(pickupReminderType({state:"paid",method}),null,method);
  assert.equal(pickupReminderType({state:"unknown",method}),null,method);
 }
 assert.equal(pickupReminderType({state:"collect",method:"Pix"}),null);
 assert.equal(pickupReminderType({state:"paid",method:"Cartão na entrega"}),null);
 assert.equal(pickupReminderType({state:"unknown",method:"Dinheiro"}),null);
 assert.equal(pickupReminderType(undefined),null);
});
test("o modal mantém textos e ações EXATOS do esboço",()=>{
 for(const text of ["Leve a maquininha","Estou com a maquininha","Leve o troco",
  "Troco conferido","Troco para:","Troco necessário:","Valor a cobrar:",
  "Este pedido será pago no cartão na entrega.","Este pedido será pago em dinheiro na entrega."]) {
  assert.ok(moduleCode.includes(text),text);
 }
 assert.match(moduleCode,/showModal\(\)/);
 assert.match(moduleCode,/dialog\.addEventListener\("cancel"/);
 assert.match(moduleCode,/onConfirm\(\)/);
 assert.match(moduleCode,/if\(\(await onConfirm\(\)\)===true\)/);
 assert.match(css,/\.pitacco-pickup-modal::backdrop/);
});
test("não registra coleta antes do consentimento no modal; mantém RPC do lojista",()=>{
 assert.match(html,/showPickupReminder/);
 assert.match(html,/requestCourierPickup\(d\)/);
 assert.match(html,/collectCourierOrder\(d\)/);
 assert.match(html,/pitacco_driver_collect/);
 assert.match(html,/ifoodDriverAction\(d\.id,"dispatch"\)/);
 assert.match(html,/const collectButton=createAction\("Cheguei à loja","primary",\(\)=>requestCourierPickup\(d\)\)/);
 assert.match(html,/collectButton\.setAttribute\("aria-label","Cheguei à loja"\)/);
});

test("voucher displays the machine reminder and correct payment label",()=>{assert.match(moduleCode,/Voucher na entrega/);assert.match(moduleCode,/maquininha habilitada para voucher/);assert.match(moduleCode,/isVoucher\?voucherLabel\(payment.method\)/);});

test("preserva bandeira de voucher selecionada, sem inventar bandeira",()=>{
 for(const [method,expected] of [["voucher_alelo","Voucher Alelo"],["Vale-refeição — VR","Voucher VR"],["MEAL_VOUCHER — SODEXO","Voucher Sodexo"],["Vale-refeição — Pluxee","Voucher Pluxee"],["voucher_ticket","Voucher Ticket"],["Voucher Ben","Voucher Ben"],["VOUCHER","Voucher na entrega"]]){
 assert.equal(voucherLabel(method),expected);assert.equal(pickupReminderType({state:"collect",method}),"card");assert.equal(pickupReminderType({state:"paid",method}),null);
 }
});

test("inclui todas as bandeiras de voucher e Pix na maquininha sem cobrar pagos online",()=>{
 for(const method of ["voucher_alelo","voucher_pluxee","voucher_vr","voucher_ticket","voucher_sodexo","Voucher Ben","VR Alimentação","Pix na maquininha","pix_maquininha","Cartão de crédito","Cartão de débito"]){
  assert.equal(pickupReminderType({state:"collect",method}),"card",method);
  for(const state of ["paid","no_collect","unknown"])assert.equal(pickupReminderType({state,method}),null,method);
 }
 assert.match(html,/if\(error\)throw Error\("Não foi possível conferir o pagamento/);
 assert.match(html,/if\(!current\?\.payment\)throw Error/);
});

test("equipamento de voucher sem confirmação financeira: alerta obrigatório, nunca autoriza cobrar",()=>{
 for(const [method,brand] of [["Alelo","Voucher Alelo"],["Pluxee (Sodexo)","Voucher Pluxee"],["VR Benefícios","Voucher VR"],["Ticket","Voucher Ticket"],["voucher_vr","Voucher VR"],["Pix na maquininha",null],["Cartão de débito",null]]){
  assert.equal(pickupEquipmentReminderType({state:"collect",method}),"card");
  assert.equal(pickupEquipmentReminderType({state:"unknown",method}),"card");
  assert.equal(pickupEquipmentReminderType({state:"paid",method}),null);
  assert.equal(pickupEquipmentReminderType({state:"no_collect",method}),null);
  assert.equal(pickupReminderType({state:"unknown",method}),null);
  if(brand){assert.equal(voucherLabel(method),brand);assert.equal(voucherMethod(method),true);}
 }
 assert.equal(pickupEquipmentReminderType({state:"unknown",method:"Pix"}),null);
 assert.match(moduleCode,/Não cobre o cliente sem confirmação/);
 assert.match(html,/if\(pickupEquipmentReminderType\(payment\)\)/);
});
