import {money} from "./payment-ui.mjs";
import {voucherMethod,voucherLabel} from "./pickup-reminder.mjs";

let activeDialog=null;
function el(tag,cls,txt){
 const n=document.createElement(tag);
 if(cls)n.className=cls;
 if(txt!==undefined)n.textContent=String(txt);
 return n;
}
function icon(kind){
 const span=el("span","delivery-sheet-icon delivery-sheet-icon--"+kind);
 const figures={
  arrive:"⌖",paid:"✓",card:"▣",cash:"R$",code:"▣",done:"✓",warning:"!"
 };
 span.textContent=figures[kind]||"✓";
 span.setAttribute("aria-hidden","true");
 return span;
}
function sourceLabel(source){
 return ({proprio:"Pitacco",ifood:"iFood","99food":"99Food",keeta:"Keeta"})[source]||"Loja";
}
function paymentVariant(payment){
 const method=String(payment?.method||"").toLocaleLowerCase("pt-BR");
 return /dinheiro|cash|espécie/.test(method)?"cash":(voucherMethod(method)||/cart[aã]o|maquininha|credit|debit|card/.test(method))?"card":"paid";
}
function modalBase(delivery,titleId){
 if(activeDialog)return null;
 const previous=document.activeElement;
 const dlg=el("dialog","pitacco-delivery-sheet");
 dlg.id="deliveryFinishDialog";
 dlg.dataset.deliveryId=String(delivery.id);
 dlg.setAttribute("aria-labelledby",titleId);
 dlg.setAttribute("aria-modal","true");
 const body=el("div","delivery-sheet-body");
 const drag=el("div","delivery-sheet-handle");
 drag.setAttribute("aria-hidden","true");
 const x=el("button","delivery-sheet-x","×");x.type="button";x.setAttribute("aria-label","Fechar janela");
 const content=el("div","delivery-sheet-content");
 const error=el("p","delivery-sheet-error","");
 error.setAttribute("role","alert");error.hidden=true;
 body.append(drag,x,content,error);
 dlg.append(body);
 document.body.append(dlg);
 activeDialog=dlg;
 let running=false,closed=false;
 const close=()=>{
  if(running||closed)return false;
  closed=true;
  if(dlg.open)dlg.close();
  dlg.remove();activeDialog=null;
  if(previous?.isConnected&&previous.focus)previous.focus({preventScroll:true});
  return true;
 };
 const setBusy=value=>{
  running=!!value;
  dlg.setAttribute("aria-busy",String(running));
  for(const b of dlg.querySelectorAll("button"))b.disabled=running;
 };
 const fail=msg=>{error.textContent=String(msg||"Não foi possível confirmar. Tente novamente.");error.hidden=false;};
 const clear=()=>{error.hidden=true;error.textContent="";};
 x.addEventListener("click",()=>close());
 dlg.addEventListener("cancel",event=>{event.preventDefault();close();});
 dlg.showModal();
 return {dlg,content,error,close,setBusy,fail,clear,isClosed:()=>closed,isRunning:()=>running};
}
function header(ctx,{kind,title,text,delivery}){
 ctx.content.replaceChildren();
 ctx.clear();
 const h=el("div","delivery-sheet-head");
 const pic=icon(kind);
 const titleEl=el("h2","delivery-sheet-title",title);
 titleEl.id="delivery-action-title";
 h.append(pic,titleEl,el("p","delivery-sheet-lead",text));
 const order=el("div","delivery-sheet-order");
 const badge=el("strong","",delivery?.public_number?"Pedido #"+delivery.public_number:"Pedido da loja");
 order.append(badge,el("span","",sourceLabel(delivery.source)));
 h.append(order);
 ctx.content.append(h);
}
function buttons(ctx,items){
 const bar=el("div","delivery-sheet-buttons");
 for(const item of items){
  const b=el("button","delivery-sheet-button "+(item.main?"is-primary":"is-secondary"),item.label);
  b.type="button";
  b.addEventListener("click",item.onClick);
  bar.append(b);
 }
 ctx.content.append(bar);
}
export async function showArrivalConfirmation({delivery,onConfirm}){
 const ctx=modalBase(delivery,"delivery-action-title");
 if(!ctx)return false;
 let resolve,settled=false;
 const outcome=new Promise(done=>{resolve=done;});
 const settle=value=>{if(!settled){settled=true;resolve(!!value);}};
 const close=success=>{
  if(ctx.isRunning())return;
  // Resolva antes do evento "close" (nativo ou imediato no WebView).
  settle(success);ctx.close();
 };
 // X e Voltar do Android nunca registram chegada.
 ctx.dlg.addEventListener("close",()=>settle(false),{once:true});
 header(ctx,{kind:"arrive",title:"Cheguei na entrega",
  text:"Confirme que você realmente chegou ao endereço do cliente. Esta chegada será registrada para a loja.",
  delivery});
 buttons(ctx,[
  {label:"Cancelar",onClick:()=>close(false)},
  {label:"Confirmar chegada",main:true,onClick:async()=>{
   if(ctx.isRunning())return;
   ctx.setBusy(true);
   try{
    if((await onConfirm())!==true)throw Error("O servidor não confirmou a chegada. Verifique a conexão.");
    // A confirmação não marca o pedido como concluído.
    ctx.setBusy(false);close(true);
   }catch(e){ctx.setBusy(false);ctx.fail(e?.message);}
  }}
 ]);
 return outcome;
}
function paymentDetails(ctx,payment){
 const wrap=el("div","delivery-sheet-payment");
 const method=voucherMethod(payment?.method)?voucherLabel(payment.method):String(payment?.method||"Forma não informada");
 const entries=[["Forma de pagamento",method]];
 if(payment.amount!=null)entries.push(["Valor a receber",money(payment.amount)]);
 if(paymentVariant(payment)==="cash"&&payment.change_for!=null){
  entries.push(["Troco para",money(payment.change_for)]);
  if(payment.change_due!=null)entries.push(["Troco a devolver",money(payment.change_due)]);
 }
 for(const [label,value]of entries){
  const row=el("div","delivery-sheet-payment-row");
  row.append(el("span","",label),el("strong","",value));
  wrap.append(row);
 }
 ctx.content.append(wrap);
}
function paymentStep(ctx,delivery,payment,{onConfirmPayment,onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed}){
 const kind=paymentVariant(payment);
 header(ctx,{kind,title:"Confirmar recebimento",
  text:kind==="card"?(voucherMethod(payment.method)?"Você recebeu o pagamento em voucher na maquininha? Confirme apenas se a transação foi realmente aprovada.":"Você recebeu o pagamento na maquininha? Confirme apenas se a transação foi realmente aprovada."):kind==="cash"
   ?"Você recebeu o valor em dinheiro e entregou o troco, quando necessário?":
   "Você recebeu o valor do cliente? Confirme somente após o recebimento.",
  delivery});
 paymentDetails(ctx,payment);
 const note=el("p","delivery-sheet-notice",
  "Este botão registra o recebimento declarado pelo entregador. Não aprova transações no banco ou na maquininha.");
 ctx.content.append(note);
 buttons(ctx,[
  {label:"Não, voltar",onClick:()=>ctx.close()},
  {label:"Sim, recebi",main:true,onClick:async()=>{
   if(ctx.isRunning())return;
   ctx.setBusy(true);
   try{
    const result=await onConfirmPayment();
    if(result?.state!=="paid"||result?.received_by_courier!==true)
     throw Error("O recebimento não foi confirmado no Pitacco. Tente novamente.");
    ctx.setBusy(false);
    codeStep(ctx,delivery,result,{onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed});
   }catch(e){ctx.setBusy(false);ctx.fail(e?.message||"Pagamento não confirmado. Tente novamente.");}
  }}
 ]);
}
function addPinInput(ctx,delivery){
 const own=delivery.source==="proprio";
 const configured=Number(delivery.code_length);
 const max=own&&Number.isInteger(configured)&&configured>=4&&configured<=8?configured:own?6:4;
 const wrap=el("div","delivery-sheet-pin-wrap");
 const input=el("input","verify-input delivery-sheet-pin-input");
 input.type="text";input.inputMode="numeric";input.autocomplete="one-time-code";
 input.maxLength=max;input.pattern="[0-9]{"+max+"}";
 input.setAttribute("aria-label",own?"Código Pitacco de "+max+" dígitos":delivery.source==="99food"?"Código 99Food de 4 dígitos":"Código iFood de 4 dígitos");
 input.placeholder=own?"Código de "+max+" dígitos":delivery.source==="99food"?"Código 99Food (4 dígitos)":"Código iFood (4 dígitos)";
 const error=el("p","verify-error","");
 error.hidden=true;error.setAttribute("role","status");error.setAttribute("aria-live","polite");
 error.id="verify-error-"+delivery.id;
 input.setAttribute("aria-describedby",error.id);
 input.setAttribute("aria-invalid","false");
 if(own){
  const cells=el("div","delivery-sheet-pin-cells");
  const spans=Array.from({length:max},()=>el("span","delivery-sheet-pin-cell","—"));
  for(const cell of spans)cells.append(cell);
  cells.setAttribute("style","grid-template-columns:repeat("+max+",minmax(0,1fr))");
  wrap.append(cells);
  wrap.classList.add("is-six-digit");
  wrap.addEventListener("click",()=>input.focus());
  const update=()=>{
   input.value=input.value.replace(/[^0-9]/g,"").slice(0,max);
   for(let i=0;i<max;i++)spans[i].textContent=input.value.charAt(i)||"—";
   error.hidden=true;input.setAttribute("aria-invalid","false");
  };
  input.addEventListener("input",update);update();
 }else{
  input.addEventListener("input",()=>{
   input.value=input.value.replace(/[^0-9]/g,"").slice(0,4);
   error.hidden=true;input.setAttribute("aria-invalid","false");
  });
 }
 wrap.append(input,error);
 ctx.content.append(wrap);
 return input;
}
function addIfoodFallback(ctx,onProviderRetry){
 const wrap=el("details","delivery-sheet-ifood-help");
 wrap.append(el("summary","","Não conseguiu validar pelo código?"));
 const note=el("p","","Use a confirmação oficial do iFood. O pedido só será concluído após a validação do provedor.");
 const officialUrl="https://confirmacao-entrega-propria.ifood.com.br/";
 const link=el("a","delivery-sheet-official","Abrir confirmação no iFood");
 link.href=officialUrl;
 link.target=window.PitaccoPush?.postMessage?"_self":"_blank";
 link.rel="noopener noreferrer";
 link.addEventListener("click",e=>{
  if(window.PitaccoPush?.postMessage){e.preventDefault();window.location.assign(officialUrl);}
 });
 const copy=el("button","delivery-sheet-copy","Copiar link para o navegador");copy.type="button";
 copy.addEventListener("click",async()=>{
  try{await navigator.clipboard.writeText(officialUrl);copy.textContent="Link copiado!";}
  catch{window.prompt("Copie o endereço e abra no navegador:",officialUrl);}
 });
 wrap.append(note,link,copy);
 if(typeof onProviderRetry==="function"){
  const retry=el("button","delivery-sheet-copy","Tentar avisar iFood da chegada");
  retry.type="button";
  retry.addEventListener("click",async()=>{
   try{await onProviderRetry();retry.textContent="Solicitação enviada";}catch(e){ctx.fail(e.message);}
  });
  wrap.append(retry);
 }
 ctx.content.append(wrap);
}
function successStep(ctx,delivery,withoutCode=false){
 if(delivery.source==="ifood")ctx.dlg.dataset.providerConfirmed="true";
 header(ctx,{kind:"done",title:withoutCode?"Concluído sem código!":"Entrega concluída!",
  text:withoutCode?"Pedido concluído. A loja verá a sinalização de entrega sem código no painel e no Windows.":"Pedido finalizado com sucesso e atualizado no Pitacco. O ganho é contabilizado conforme os valores configurados pela loja.",
  delivery});
 const yes=el("div","delivery-sheet-success","✓ Entrega registrada no sistema do lojista");
 ctx.content.append(yes);
 buttons(ctx,[{label:"Fechar",main:true,onClick:()=>ctx.close()}]);
}
// The iFood may publish a verified CONCLUDED event while the courier is still
// viewing the PIN modal. Observe ONLY the authenticated exact-delivery status.
// This never writes a delivery status, guesses a PIN, or repeats provider calls.
function watchOfficialIfoodCompletion(ctx,delivery,onCheckCompletion,onMarketplaceConfirmed){
 if(delivery.source!=="ifood"||typeof onCheckCompletion!=="function"||ctx.ifoodWatchStarted)return;
 ctx.ifoodWatchStarted=true;
 let timer=null;
 const poll=async()=>{
  if(ctx.isClosed()||ctx.dlg.dataset.providerConfirmed==="true")return;
  if(ctx.isRunning()){timer=setTimeout(poll,1200);return;}
  let confirmed=false;
  try{confirmed=(await onCheckCompletion())===true;}catch{/* Offline is not completion. */}
  if(ctx.isClosed()||ctx.dlg.dataset.providerConfirmed==="true")return;
  if(ctx.isRunning()){timer=setTimeout(poll,1200);return;}
  if(confirmed){
   ctx.dlg.dataset.providerConfirmed="true";
   successStep(ctx,delivery);
   // Render success immediately; dashboard refresh is best-effort and asynchronous.
   if(typeof onMarketplaceConfirmed==="function")
    void Promise.resolve().then(onMarketplaceConfirmed).catch(()=>{});
   return;
  }
  timer=setTimeout(poll,1500);
 };
 timer=setTimeout(poll,300);
 ctx.dlg.addEventListener("close",()=>clearTimeout(timer),{once:true});
}
function codeStep(ctx,delivery,payment,{onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed}){
 // Display the official four-digit PIN form immediately, but never POST
 // until the authenticated exact-delivery endpoint confirms readiness.
 // A failed status query must not hide the input or authorize a bypass.
 const is99=delivery.source==="99food";
 const canCheck99=is99&&typeof onCheckCompletion==="function";
 let status99;
 const read99=async()=>{try{return await onCheckCompletion();}catch{return "unavailable";}};
 if(!["proprio","ifood"].includes(delivery.source)&&!canCheck99){
  header(ctx,{kind:"warning",title:"Confirmação indisponível",
   text:"A verificação oficial do código desta plataforma ainda está em homologação. A entrega não será concluída manualmente.",delivery});
  buttons(ctx,[{label:"Voltar",main:true,onClick:()=>ctx.close()}]);
  return;
 }
 if(canCheck99)status99=read99();
 if(delivery.source==="proprio"&&delivery.confirmation_mode==="manual"){
  header(ctx,{kind:"arrive",title:"Confirmar entrega",text:"Pedido lançado pela loja. Confirme somente após entregar ao cliente. Não é necessário código.",delivery});
  if(payment?.state==="unknown")ctx.content.append(
   el("p","delivery-sheet-warning","Pagamento sem confirmação no Pitacco. Confira a situação com a loja antes de concluir."));
  buttons(ctx,[
   {label:"Cancelar",onClick:()=>ctx.close()},
   {label:"Confirmar entrega",main:true,onClick:async()=>{
    if(ctx.isRunning())return;
    ctx.setBusy(true);ctx.clear();
    try{
     if((await onVerifyCode(""))!==true)throw Error("Entrega não confirmada. Verifique a conexão e tente novamente.");
     ctx.setBusy(false);successStep(ctx,delivery);
    }catch(err){ctx.setBusy(false);ctx.fail(err?.message||"Não foi possível confirmar a entrega.");}
   }}
  ]);
  return;
 }
 header(ctx,{kind:"code",title:"Confirmar entrega",
  text:delivery.source==="proprio"
    ?"Digite o código de "+Number(delivery.code_length||6)+" dígitos informado pelo cliente."
    :delivery.source==="99food"?"Digite o código de 4 dígitos da 99Food. Ele será validado diretamente na 99Food.":"Digite o código de 4 dígitos do iFood. Ele será validado diretamente no iFood.",
  delivery});
 if(payment?.state==="unknown")ctx.content.append(
  el("p","delivery-sheet-warning","Pagamento sem confirmação no Pitacco. Confira a situação com a loja antes de concluir."));
 const input=addPinInput(ctx,delivery);
 const form=el("form","delivery-sheet-code-form");form.noValidate=true;
 // Move the input and the visual pin slots into the real form.
 const pin=ctx.content.querySelector(".delivery-sheet-pin-wrap");
 form.append(pin);
 // Only own-store deliveries may use this audited alternative. Never for iFood or other marketplaces.
 if(delivery.source==="proprio" && typeof onCompleteWithoutCode==="function"){
  const noCode=el("button","delivery-sheet-without-code","Cliente não possui o código");
  noCode.type="button";
  noCode.addEventListener("click",()=>{
   if(ctx.isRunning())return;
   header(ctx,{kind:"warning",title:"Concluir sem código?",
    text:"Confirme somente se o pedido já foi entregue ao cliente. A loja será avisada de que a entrega foi concluída sem código.",
    delivery});
   buttons(ctx,[
    {label:"Voltar ao código",onClick:()=>codeStep(ctx,delivery,payment,{onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed})},
    {label:"Sim, entregar sem código",main:true,onClick:async()=>{
     if(ctx.isRunning())return;
     ctx.setBusy(true);ctx.clear();
     try{
      if((await onCompleteWithoutCode())!==true)throw Error("O servidor não confirmou a entrega sem código.");
      ctx.setBusy(false);successStep(ctx,delivery,true);
     }catch(err){ctx.setBusy(false);ctx.fail(err?.message||"Não foi possível finalizar esta entrega.");}
    }}
   ]);
  });
  form.append(noCode);
 }
 const bar=el("div","delivery-sheet-buttons");
 const cancel=el("button","delivery-sheet-button is-secondary","Cancelar");
 cancel.type="button";cancel.addEventListener("click",()=>ctx.close());
 const finish=el("button","delivery-sheet-button is-primary","Finalizar entrega");
 finish.type="submit";
 bar.append(cancel,finish);form.append(bar);
 form.addEventListener("submit",async event=>{
  event.preventDefault();
  if(ctx.isRunning())return;
  const digits=input.value.trim();
  const expected=delivery.source==="proprio"?Number(delivery.code_length||6):4;
  const valid=/^[0-9]+$/.test(digits)&&digits.length===expected;
  if(!valid){
   const msg="Informe o código de "+expected+" dígitos.";
   const error=ctx.content.querySelector(".verify-error");
   if(error){error.textContent=msg;error.hidden=false;}
   else ctx.fail(msg);
   input.setAttribute("aria-invalid","true");return;
  }
  ctx.setBusy(true);ctx.clear();
  try{
   if(canCheck99){
    let status=await status99;
    if(status!=="ready"&&status!=="confirmed")status=await read99();
    status99=Promise.resolve(status);
    if(status==="confirmed"){
     input.value="";ctx.setBusy(false);
     try{await onMarketplaceConfirmed?.();}catch{}
     successStep(ctx,delivery);return;
    }
    if(status!=="ready"){
     ctx.setBusy(false);
     ctx.fail("A 99Food ainda não liberou a confirmação. O código não foi enviado. Tente finalizar novamente.");
     return;
    }
    // Revalidate at the server before every actual POST. Only a definitive
    // invalid-code response or never-sent result allows another submission.
    status99=undefined;
   }
   const confirmation=await onVerifyCode(digits);
   if(confirmation==="invalid_code"&&["ifood","99food"].includes(delivery.source)){
    const error=ctx.content.querySelector(".verify-error");
    if(error){error.textContent="Código incorreto. Confira com o cliente e tente novamente.";error.hidden=false;}
    input.setAttribute("aria-invalid","true");
    ctx.setBusy(false);
    return;
   }
   if(confirmation==="not_sent"&&delivery.source==="99food"){
    ctx.setBusy(false);
    ctx.fail("Não foi possível enviar o código à 99Food. Verifique a conexão e tente novamente.");
    return;
   }
   if(confirmation==="pending"&&delivery.source==="99food"){
    ctx.setBusy(false);
    input.value="";
    header(ctx,{kind:"code",title:"Aguardando confirmação da 99Food",
     text:"Não envie o código novamente. Atualize a lista ou solicite à loja a conferência da entrega oficial.",
     delivery});
    const check=async()=>{
     if(ctx.isRunning()||ctx.isClosed())return;
     ctx.setBusy(true);
     let status;try{status=await onCheckCompletion?.();}catch{}
     if(ctx.isClosed())return;
     ctx.setBusy(false);
     if(status==="confirmed"){
      try{await onMarketplaceConfirmed?.();}catch{}
      successStep(ctx,delivery);
     }else ctx.fail("A confirmação oficial ainda está pendente. Não reenvie o código.");
    };
    buttons(ctx,[{label:"Fechar",onClick:()=>ctx.close()},{label:"Consultar confirmação",main:true,onClick:check}]);
    void check();
    return;
   }
   if(confirmation==="pending"&&delivery.source==="ifood"){
    // An uncertain network result is NOT a bad PIN. Keep the modal open
    // in a neutral waiting state and reconcile exact-delivery status.
    ctx.setBusy(false);
    header(ctx,{kind:"code",title:"Aguardando confirmação do iFood",
     text:"O iFood pode já ter concluído este pedido. Estamos consultando a confirmação oficial automaticamente. Não digite o código novamente enquanto sincroniza.",
     delivery});
    buttons(ctx,[
     {label:"Fechar",onClick:()=>ctx.close()},
     {label:"Voltar ao código",main:true,onClick:()=>codeStep(ctx,delivery,payment,{onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed})}
    ]);
    return;
   }
   if(confirmation!==true){
    const notice=ctx.content.querySelector(".verify-error");
    throw Error(notice&&!notice.hidden?notice.textContent:"Código não confirmado. Confira e tente novamente.");
   }
   input.value="";ctx.setBusy(false);successStep(ctx,delivery);
  }catch(err){
   ctx.setBusy(false);
   const pinError=ctx.content.querySelector(".verify-error");
   if(pinError&&!pinError.hidden){input.setAttribute("aria-invalid","true");return;}
   ctx.fail(err?.message||"Não foi possível validar o código.");
  }
 });
 ctx.content.append(form);
 if(canCheck99){
  void status99.then(async status=>{
   if(status!=="confirmed"||ctx.isClosed()||ctx.isRunning())return;
   input.value="";
   try{await onMarketplaceConfirmed?.();}catch{}
   if(!ctx.isClosed())successStep(ctx,delivery);
  });
 }
 if(delivery.source==="ifood"){
  addIfoodFallback(ctx,onProviderRetry);
  watchOfficialIfoodCompletion(ctx,delivery,onCheckCompletion,onMarketplaceConfirmed);
 }
 // Open the keyboard only after the sheet is visible.
 input.focus({preventScroll:true});
}
export function showDeliveryFinish({delivery,payment,onConfirmPayment,onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed}){
 const ctx=modalBase(delivery,"delivery-action-title");
 if(!ctx)return false;
 const args={onConfirmPayment,onVerifyCode,onProviderRetry,onCompleteWithoutCode,onCheckCompletion,onMarketplaceConfirmed};
 if(delivery.source==="99food" && (!["paid","collect"].includes(payment?.state) || (payment.state==="collect" && (payment.amount==null || !Number.isFinite(Number(payment.amount)) || Number(payment.amount)<=0)))){
  header(ctx,{kind:"warning",title:"Pagamento a verificar",text:"Não foi possível confirmar o valor ou a situação do pagamento. Atualize a entrega e tente novamente antes de solicitar o código.",delivery});
  buttons(ctx,[{label:"Voltar",main:true,onClick:()=>ctx.close()}]);
 }else if(payment?.state==="collect")paymentStep(ctx,delivery,payment,args);
 else codeStep(ctx,delivery,payment,args);
 return true;
}

// A lost HTTP response or a CONCLUDED webhook racing the PIN result must not
// cause a second provider mutation. Only the authenticated, exact-delivery
// terminal status RPC may recover an uncertain response.
export async function reconcileIfoodConfirmation(verify,readCompletion,{
 attempts=3,delayMs=300,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms))
}={}){
 // Verify the PIN with the provider ONCE. The official iFood endpoint
 // validates and concludes a merchant-delivery order on {valid:true}.
 // Our handler reports delivered only AFTER persisting the confirmation.
 try{
  const result=await verify();
  if(result?.verified===true&&result?.delivered===true)return "confirmed";
  if(result?.provider_state==="invalid_code"){
   try{if(await readCompletion()===true)return "confirmed";}catch{}
   return "invalid_code";
  }
 }catch(error){
  if(error?.providerState==="invalid_code"||(error?.status===409&&/iFood não validou esse código|código incorreto|código inválido/i.test(String(error?.message)))){
   try{if(await readCompletion()===true)return "confirmed";}catch{}
   return "invalid_code";
  }
 }
 // On ambiguous HTTP outcomes, query our authoritative exact-delivery
 // completion RPC. Never post the same PIN again during reconciliation.
 for(let attempt=0;attempt<Math.max(1,Math.min(3,attempts));attempt++){
  if(attempt>0)await sleep(delayMs);
  try{if(await readCompletion()===true)return "confirmed";}
  catch{/* Unavailable is not success; subsequent bounded poll is read-only. */}
 }
 return "pending";
}
