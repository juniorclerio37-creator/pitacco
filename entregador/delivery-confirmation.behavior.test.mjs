import test from "node:test";
import assert from "node:assert/strict";
import {showDeliveryFinish,showArrivalConfirmation,reconcileIfoodConfirmation} from "./delivery-confirmation.mjs";

class FakeElement {
 constructor(tag){
  this.tagName=tag;this.children=[];this.parent=null;this.attributes={};
  this.listeners={};this.className="";this.textContent="";this.disabled=false;
  this.hidden=false;this.open=false;this.dataset={};this.value="";
  this.classList={add:(...names)=>{this.className=[...new Set([...this.className.split(/\s+/).filter(Boolean),...names])].join(" ")}};
 }
 setAttribute(name,value){this.attributes[name]=String(value);if(name==="id")this.id=String(value)}
 append(...children){
  for(const child of children){
   if(child.parent)child.parent.children=child.parent.children.filter(x=>x!==child);
   this.children.push(child);child.parent=this;
  }
 }
 replaceChildren(...children){
  for(const child of this.children)child.parent=null;
  this.children=[];this.append(...children);
 }
 addEventListener(name,fn){(this.listeners[name]??=[]).push(fn)}
 async emit(name,event={}){
  for(const fn of this.listeners[name]||[])await fn({...event,
   preventDefault:()=>{},target:this,currentTarget:this});
 }
 remove(){
  if(this.parent)this.parent.children=this.parent.children.filter(x=>x!==this);
  this.parent=null;
 }
 close(){this.open=false;for(const fn of this.listeners.close||[])fn({})}
 showModal(){this.open=true}
 focus(){globalThis.document.activeElement=this}
 querySelector(selector){return find(this,selector)}
 querySelectorAll(selector){const out=[];function walk(node){
  for(const c of node.children){if(matches(c,selector))out.push(c);walk(c)}
 }walk(this);return out}
}
function matches(node,selector){
 if(selector==="button")return node.tagName==="button";
 if(selector.startsWith("."))return node.className.split(/\s+/).includes(selector.slice(1));
 if(selector.startsWith("#"))return node.id===selector.slice(1);
 return node.tagName===selector;
}
function find(node,selector){return node.querySelectorAll(selector)[0]||null}
function textOf(node){return [node.textContent,...node.children.map(textOf)].join(" ")}
function buttonWith(root,label){return root.querySelectorAll("button").find(x=>x.textContent===label)}
function setup(){
 const body=new FakeElement("body");
 globalThis.document={body,activeElement:null,
  createElement:tag=>new FakeElement(tag)};
 globalThis.window={PitaccoPush:undefined,location:{assign:()=>{}}};
 Object.defineProperty(globalThis,"navigator",{configurable:true,value:{clipboard:{writeText:async()=>{}}}});
 return body;
}
const order={id:"order-1",source:"proprio",public_number:"4587"};
const paid={state:"paid",received_by_courier:true,method:"Dinheiro",amount:42.50};
test("COD requires verified server receipt before revealing PIN, then server code validation",async()=>{
 const body=setup();
 let payments=0,codes=0;
 showDeliveryFinish({delivery:order,
  payment:{state:"collect",method:"Dinheiro",amount:42.5,change_for:50,change_due:7.5},
  onConfirmPayment:async()=>{payments++;return paid;},
  onVerifyCode:async code=>{codes++;return code==="123456";}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.ok(dlg?.open);
 assert.match(textOf(dlg),/Confirmar recebimento/);
 assert.match(textOf(dlg),/R\$[\s\u00a0]*42,50/);
 assert.equal(find(dlg,".verify-input"),null,"PIN must not be requested before paying");
 assert.equal(codes,0);
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(payments,1);
 assert.match(textOf(dlg),/Confirmar entrega/);
 const input=find(dlg,".verify-input");
 assert.ok(input,"PIN appears after a verified receipt; modal="+textOf(dlg));
 input.value="123456";await input.emit("input");
 const form=find(dlg,".delivery-sheet-code-form");
 await form.emit("submit");
 assert.equal(codes,1);
 assert.match(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Fechar").emit("click");
 assert.equal(find(body,"#deliveryFinishDialog"),null);
});
test("declined or failed receipt cannot bypass payment and cannot complete",async()=>{
 const body=setup();let codes=0;
 showDeliveryFinish({delivery:order,
  payment:{state:"collect",method:"Cartão na entrega",amount:35.90},
  onConfirmPayment:async()=>({state:"collect",received_by_courier:false}),
  onVerifyCode:async()=>{codes++;return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(find(dlg,".verify-input"),null);
 assert.match(textOf(dlg),/O recebimento não foi confirmado/);
 assert.equal(codes,0);
 await buttonWith(dlg,"Não, voltar").emit("click");
 assert.equal(find(body,"#deliveryFinishDialog"),null);
});
test("prepaid order opens code modal directly; wrong PIN does not claim delivery",async()=>{
 const body=setup();
 let received=0,attempts=0;
 showDeliveryFinish({delivery:order,
  payment:{state:"paid",method:"Online",amount:45},
  onConfirmPayment:async()=>{received++;return paid;},
  onVerifyCode:async()=>{attempts++;return false;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.ok(find(dlg,".verify-input"));
 assert.equal(received,0);
 const input=find(dlg,".verify-input");input.value="123456";await input.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(attempts,1);
 assert.doesNotMatch(textOf(dlg),/Entrega concluída!/);
 assert.match(textOf(dlg),/Código não confirmado/);
 await buttonWith(dlg,"Cancelar").emit("click");
});
test("arrival is not written before explicit confirmation",async()=>{
 const body=setup();let count=0;
 const promise=showArrivalConfirmation({delivery:order,
  onConfirm:async()=>{count++;return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.equal(count,0);
 assert.match(textOf(dlg),/Cheguei na entrega/);
 await buttonWith(dlg,"Confirmar chegada").emit("click");
 assert.equal(await promise,true);
 assert.equal(count,1);
 assert.equal(find(body,"#deliveryFinishDialog"),null);
});
test("unhomologated marketplace cannot display or verify fabricated code",async()=>{
 const body=setup();let calls=0;
 showDeliveryFinish({delivery:{...order,source:"99food"},payment:{state:"paid"},
  onConfirmPayment:async()=>{calls++;return paid;},
  onVerifyCode:async()=>{calls++;return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.match(textOf(dlg),/Confirmação indisponível/);
 assert.equal(find(dlg,".verify-input"),null);
 assert.equal(calls,0);
 await buttonWith(dlg,"Voltar").emit("click");
});


test("merchant configured four-digit PIN uses exactly four visual cells",async()=>{
 const body=setup();let codes=0;
 showDeliveryFinish({delivery:{...order,code_length:4},
  payment:{state:"paid",method:"Online",amount:24},
  onConfirmPayment:async()=>{throw Error("Already paid")},
  onVerifyCode:async code=>{codes++;return code==="1234";}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const pin=find(dlg,".delivery-sheet-pin-input");
 assert.equal(pin.maxLength,4);
 assert.equal(find(dlg,".delivery-sheet-pin-cells").children.length,4);
 pin.value="1234";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(codes,1);
 assert.match(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Fechar").emit("click");
});
test("iFood requires four digits, and its rejected code appears red without completing",async()=>{
 const body=setup();let queries=0;
 showDeliveryFinish({delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:24},
  onConfirmPayment:async()=>{throw Error("Already paid")},
  onVerifyCode:async code=>{
   queries++;
   const msg=find(body,".verify-error");
   msg.textContent="Código incorreto";msg.hidden=false;
   return false;
  }
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const pin=find(dlg,".delivery-sheet-pin-input");
 assert.equal(pin.maxLength,4);
 assert.match(pin.placeholder,/4 dígitos/);
 pin.value="1234";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(queries,1);
 assert.equal(find(dlg,".verify-error").textContent,"Código incorreto");
 assert.equal(pin.attributes["aria-invalid"],"true");
 assert.doesNotMatch(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Cancelar").emit("click");
});

test("voucher na entrega exige confirmar o recebimento na maquininha antes do código iFood",async()=>{
 const body=setup();let payments=0,codes=0;
 showDeliveryFinish({delivery:{...order,source:"ifood"},payment:{state:"collect",method:"Vale-refeição — Alelo",amount:42.5},
  onConfirmPayment:async()=>{payments++;return payments===1?{state:"collect",received_by_courier:false}:{state:"paid",received_by_courier:true,method:"VOUCHER",amount:42.5}},
  onVerifyCode:async code=>{codes++;return code==="1234"}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.match(textOf(dlg),/pagamento em voucher na maquininha/);
 assert.match(textOf(dlg),/Voucher Alelo/);
 assert.ok(find(dlg,".delivery-sheet-icon--card"));
 assert.equal(find(dlg,".verify-input"),null);
 assert.equal(codes,0);
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(find(dlg,".verify-input"),null);
 assert.equal(codes,0);
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(payments,2);
 const input=find(dlg,".verify-input");assert.equal(input.maxLength,4);
 input.value="1234";await input.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(codes,1);assert.match(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Fechar").emit("click");
});
test("voucher pago online não pede nova cobrança",async()=>{
 const body=setup();
 showDeliveryFinish({delivery:order,payment:{state:"paid",method:"voucher",amount:25},
  onConfirmPayment:async()=>{throw Error("Não deve cobrar novamente")},
  onVerifyCode:async()=>true});
 const dlg=find(body,"#deliveryFinishDialog");assert.ok(find(dlg,".verify-input"));assert.equal(buttonWith(dlg,"Sim, recebi"),undefined);
 await buttonWith(dlg,"Cancelar").emit("click");
});

test("iFood lost response reconciles exact completed delivery without resending PIN",async()=>{
 let calls=0,reads=0;
 assert.equal(await reconcileIfoodConfirmation(async()=>{calls++;throw Error("network");},async()=>{reads++;return true;}),"confirmed");
 assert.equal(calls,1);assert.equal(reads,1);
});
test("iFood invalid PIN, absent terminal proof and unavailable status cannot falsely finish",async()=>{
 let reads=0;
 const invalid=Object.assign(Error("Código incorreto"),{providerState:"invalid_code"});
 assert.equal(await reconcileIfoodConfirmation(async()=>{throw invalid;},async()=>{reads++;return true;}),"confirmed");
 assert.equal(reads,1,"Official CONCLUDED proof overrides a stale invalid-code response");
 assert.equal(await reconcileIfoodConfirmation(async()=>{throw invalid;},async()=>false),"invalid_code");
 assert.equal(await reconcileIfoodConfirmation(async()=>({verified:true,delivered:false}),async()=>false),"pending");
 assert.equal(await reconcileIfoodConfirmation(async()=>{throw Error("network");},async()=>{throw Error("unavailable");}),"pending");
 assert.equal(await reconcileIfoodConfirmation(async()=>({verified:true,delivered:true}),async()=>{throw Error("not needed");}),"confirmed");
});

test("own delivery without PIN requires a second confirmation and server success",async()=>{
 const body=setup();let calls=0,pinCalls=0;
 showDeliveryFinish({
  delivery:order,payment:{state:"paid",method:"Pix",amount:32},
  onVerifyCode:async()=>{pinCalls++;return true;},
  onCompleteWithoutCode:async()=>{calls++;return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const alternative=buttonWith(dlg,"Cliente não possui o código");
 assert.ok(alternative,"The no-code option must appear below the PIN input");
 assert.equal(calls,0);
 await alternative.emit("click");
 assert.match(textOf(dlg),/Concluir sem código/);
 assert.equal(calls,0,"Opening confirmation must not complete");
 await buttonWith(dlg,"Voltar ao código").emit("click");
 assert.ok(find(dlg,".delivery-sheet-pin-input"),"PIN input remains available");
 assert.equal(calls,0);
 await buttonWith(dlg,"Cliente não possui o código").emit("click");
 await buttonWith(dlg,"Sim, entregar sem código").emit("click");
 assert.equal(calls,1);
 assert.equal(pinCalls,0);
 assert.match(textOf(dlg),/Concluído sem código!/);
 await buttonWith(dlg,"Fechar").emit("click");
});
test("failed server confirmation never claims a no-code delivery",async()=>{
 const body=setup();let calls=0;
 showDeliveryFinish({
  delivery:order,payment:{state:"paid",method:"Pix",amount:32},
  onVerifyCode:async()=>false,
  onCompleteWithoutCode:async()=>{calls++;return false;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 await buttonWith(dlg,"Cliente não possui o código").emit("click");
 await buttonWith(dlg,"Sim, entregar sem código").emit("click");
 assert.equal(calls,1);
 assert.doesNotMatch(textOf(dlg),/Concluído sem código!/);
 assert.match(textOf(dlg),/O servidor não confirmou/);
 await find(dlg,".delivery-sheet-x").emit("click");
});
test("external marketplaces never offer no-code completion even if supplied a callback",async()=>{
 for(const source of ["ifood","99food"]){
  const body=setup();
  showDeliveryFinish({
   delivery:{...order,source},payment:{state:"paid",amount:32},
   onVerifyCode:async()=>false,onCompleteWithoutCode:async()=>true
  });
  const dlg=find(body,"#deliveryFinishDialog");
  assert.equal(buttonWith(dlg,"Cliente não possui o código"),undefined,source);
 await find(dlg,".delivery-sheet-x").emit("click");
 }
});
test("cash-on-delivery cannot bypass payment via the no-code option",async()=>{
 const body=setup();let calls=0;
 showDeliveryFinish({
  delivery:order,payment:{state:"collect",method:"Dinheiro",amount:42},
  onConfirmPayment:async()=>({state:"collect",received_by_courier:false}),
  onVerifyCode:async()=>false,
  onCompleteWithoutCode:async()=>{calls++;return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.equal(buttonWith(dlg,"Cliente não possui o código"),undefined);
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(buttonWith(dlg,"Cliente não possui o código"),undefined);
 assert.equal(calls,0);
 await find(dlg,".delivery-sheet-x").emit("click");
});

test("iFood ambiguous PIN reply polls official-completion evidence without resending PIN",async()=>{
 let posts=0,reads=0,waits=0;
 const status=await reconcileIfoodConfirmation(
  async()=>{posts++;throw Error("Lost HTTP response");},
  async()=>{reads++;return reads===2;},
  {attempts:3,delayMs:0,sleep:async()=>{waits++;}}
 );
 assert.equal(status,"confirmed");assert.equal(posts,1);
 assert.equal(reads,2);assert.equal(waits,1);
});
test("iFood ambiguous and unavailable confirmations remain pending, never fabricate completion",async()=>{
 let posts=0,reads=0;
 const status=await reconcileIfoodConfirmation(
  async()=>{posts++;return {provider_state:"submitted"};},
  async()=>{reads++;return false;},
  {attempts:3,delayMs:0,sleep:async()=>{}}
 );
 assert.equal(status,"pending");assert.equal(posts,1);assert.equal(reads,3);
});

test("official iFood CONCLUDED event closes courier PIN modal even without another code submission",async()=>{
 const body=setup();let checks=0,reflections=0,verifications=0;
 showDeliveryFinish({
  delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:29},
  onVerifyCode:async()=>{verifications++;return false;},
  onCheckCompletion:async()=>{checks++;return true;},
  onMarketplaceConfirmed:async()=>{reflections++;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 assert.match(textOf(dlg),/Confirmar entrega/);
 await new Promise(resolve=>setTimeout(resolve,430));
 assert.match(textOf(dlg),/Entrega concluída!/);
 assert.equal(checks,1);
 assert.equal(verifications,0,"Must not send or resend PIN to reflect official event");
 assert.equal(reflections,1);
 await buttonWith(dlg,"Fechar").emit("click");
});
test("iFood PIN modal never invents completion when authoritative status is false",async()=>{
 const body=setup();let checks=0;
 showDeliveryFinish({
  delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:29},
  onVerifyCode:async()=>false,
  onCheckCompletion:async()=>{checks++;return false;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 await new Promise(resolve=>setTimeout(resolve,430));
 assert.ok(checks>=1);
 assert.match(textOf(dlg),/Confirmar entrega/);
 assert.doesNotMatch(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Cancelar").emit("click");
});

test("iFood pending provider status shows neutral automatic verification, not an incorrect-PIN error",async()=>{
 const body=setup();let verifyCalls=0,reads=0;
 showDeliveryFinish({
  delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:32},
  onVerifyCode:async()=>{verifyCalls++;return "pending";},
  onCheckCompletion:async()=>{reads++;return false;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const pin=find(dlg,".delivery-sheet-pin-input");
 pin.value="1234";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(verifyCalls,1);
 assert.match(textOf(dlg),/Aguardando confirmação do iFood/);
 assert.doesNotMatch(textOf(dlg),/Código incorreto|Erro ao confirmar/);
 await new Promise(resolve=>setTimeout(resolve,430));
 assert.ok(reads>=1,"App checks official completion independently");
 await buttonWith(dlg,"Fechar").emit("click");
});
test("iFood pending becomes completed automatically when a CONCLUDED status arrives",async()=>{
 const body=setup();let reads=0,verifyCalls=0,reflected=0;
 showDeliveryFinish({
  delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:32},
  onVerifyCode:async()=>{verifyCalls++;return "pending";},
  onCheckCompletion:async()=>{reads++;return true;},
  onMarketplaceConfirmed:async()=>{reflected++;}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const pin=find(dlg,".delivery-sheet-pin-input");
 pin.value="1234";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.match(textOf(dlg),/Aguardando confirmação do iFood/);
 await new Promise(resolve=>setTimeout(resolve,430));
 assert.match(textOf(dlg),/Entrega concluída!/);
 assert.equal(reflected,1);
 assert.equal(verifyCalls,1,"The marketplace PIN must be submitted only once");
 await buttonWith(dlg,"Fechar").emit("click");
});

test("iFood officially rejects PIN: shows Código incorreto and remains on code form",async()=>{
 const body=setup();let submissions=0;
 showDeliveryFinish({
  delivery:{...order,source:"ifood"},
  payment:{state:"paid",method:"Online",amount:25},
  onVerifyCode:async()=>{submissions++;return "invalid_code";},
  onCheckCompletion:async()=>false
 });
 const dlg=find(body,"#deliveryFinishDialog");
 const input=find(dlg,".delivery-sheet-pin-input");
 input.value="9876";await input.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(submissions,1);
 assert.match(textOf(dlg),/Código incorreto\. Confira com o cliente/);
 assert.doesNotMatch(textOf(dlg),/Entrega concluída!/);
 assert.ok(find(dlg,".delivery-sheet-pin-input"),"Rejected PIN keeps input available");
 await buttonWith(dlg,"Cancelar").emit("click");
});
test("iFood invalid official code without terminal proof is never pending/success",async()=>{
 let providerPosts=0,statusReads=0;
 const result=await reconcileIfoodConfirmation(
  async()=>{providerPosts++;return {provider_state:"invalid_code"};},
  async()=>{statusReads++;return false;}
 );
 assert.equal(result,"invalid_code");
 assert.equal(providerPosts,1);
 assert.equal(statusReads,1);
});

test("99Food shows four-digit input immediately and sends only after exact-delivery authorization",async()=>{
 const body=setup();let posts=0,checks=0;
 showDeliveryFinish({delivery:{...order,source:"99food"},payment:{state:"paid"},
  onCheckCompletion:async()=>{checks++;return "ready";},
  onVerifyCode:async code=>{posts++;assert.equal(code,"0123");return "invalid_code";},
  onCompleteWithoutCode:async()=>{throw Error("no bypass")}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 await Promise.resolve();await Promise.resolve();
 const pin=find(dlg,".verify-input");
 assert.ok(pin);assert.equal(pin.maxLength,4);assert.equal(checks,1);
 assert.equal(buttonWith(dlg,"Cliente não possui o código"),undefined);
 pin.value="0123";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(posts,1);assert.match(textOf(dlg),/Código incorreto/);
 assert.doesNotMatch(textOf(dlg),/Entrega concluída!/);
 await find(dlg,".delivery-sheet-x").emit("click");
});
test("99Food uncertain code is never posted again; read-only proof can finish",async()=>{
 const body=setup();let posts=0,checks=0,confirmed=0;
 showDeliveryFinish({delivery:{...order,source:"99food"},payment:{state:"paid"},
  onCheckCompletion:async()=>++checks===1?"ready":"confirmed",
  onMarketplaceConfirmed:async()=>{confirmed++;},
  onVerifyCode:async()=>{posts++;return "pending";}
 });
 const dlg=find(body,"#deliveryFinishDialog");
 await Promise.resolve();await Promise.resolve();
 const pin=find(dlg,".verify-input");assert.ok(pin);
 pin.value="1234";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 await Promise.resolve();await Promise.resolve();
 assert.equal(posts,1);assert.equal(checks,2);assert.equal(confirmed,1);
 assert.match(textOf(dlg),/Entrega concluída!/);
 await find(dlg,".delivery-sheet-x").emit("click");
});

test("99Food unavailable preflight preserves PIN and permits a later authorized submission",async()=>{
 const body=setup();let checks=0,posts=0;
 showDeliveryFinish({delivery:{...order,source:"99food"},payment:{state:"paid"},
  onCheckCompletion:async()=>++checks<=2?"unavailable":"ready",
  onVerifyCode:async code=>{posts++;assert.equal(code,"0123");return true;}
 });
 const dlg=find(body,"#deliveryFinishDialog"),pin=find(dlg,".verify-input");
 assert.ok(pin);assert.equal(pin.maxLength,4);
 pin.value="0123";await pin.emit("input");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(posts,0);assert.match(textOf(dlg),/código não foi enviado/);
 assert.equal(pin.value,"0123");
 await find(dlg,".delivery-sheet-code-form").emit("submit");
 assert.equal(posts,1);assert.match(textOf(dlg),/Entrega concluída!/);
 await buttonWith(dlg,"Fechar").emit("click");
});


test("99Food cash collection displays exact amount before provider PIN",async()=>{
 const body=setup();let payments=0,checks=0;
 showDeliveryFinish({delivery:{...order,source:"99food"},
  payment:{state:"collect",method:"Dinheiro",amount:30.04,change_for:50,change_due:19.96},
  onConfirmPayment:async()=>{payments++;return {state:"paid",received_by_courier:true,method:"Dinheiro",amount:30.04};},
  onCheckCompletion:async()=>{checks++;return "ready";},onVerifyCode:async()=>true});
 const dlg=find(body,"#deliveryFinishDialog");
 assert.match(textOf(dlg),/R\$[\s\u00a0]*30,04/);
 assert.match(textOf(dlg),/Confirmar recebimento/);
 assert.equal(find(dlg,".verify-input"),null);
 assert.equal(checks,0);
 await buttonWith(dlg,"Sim, recebi").emit("click");
 assert.equal(payments,1);
 assert.equal(find(dlg,".verify-input").maxLength,4);
 await buttonWith(dlg,"Cancelar").emit("click");
});
test("99Food unknown payment or invalid collection amount never opens PIN",async()=>{
 for(const payment of [undefined,{state:"unknown",method:"Dinheiro"},{state:"collect",amount:null},{state:"collect",amount:0},{state:"collect",amount:"invalid"}]){
  const body=setup();let checks=0;
  showDeliveryFinish({delivery:{...order,source:"99food"},payment,
   onCheckCompletion:async()=>{checks++;return "ready";},onVerifyCode:async()=>true});
  const dlg=find(body,"#deliveryFinishDialog");
  assert.match(textOf(dlg),/Pagamento a verificar/);
  assert.equal(find(dlg,".verify-input"),null);
  assert.equal(checks,0);
  await buttonWith(dlg,"Voltar").emit("click");
 }
});
