import {money} from "./payment-ui.mjs";
import {pickupReminderType,voucherMethod} from "./pickup-reminder.mjs";
import {courierActionStage} from "./delivery-flow.mjs";

// Um teste interno de FCM não é pedido comercial, não tem cliente real nem PIN.
// Identificação restrita evita ocultar pedidos legítimos com dados incompletos.
export function isNotificationDiagnostic(delivery){
 return delivery?.source==="proprio" &&
  delivery.order_id==null &&
  /^PITACCO_FCM_DIAG_[0-9]{8}_[0-9]+$/.test(String(delivery.notes||"")) &&
  /^TESTE INTERNO PITACCO\b/.test(String(delivery.customer_name||"")) &&
  /^SEM DESTINO\s*[—–-]\s*TESTE DE NOTIFICAÇÃO\b/.test(String(delivery.address||""));
}

export function deliveryBucket(delivery){
 if(!delivery || ["entregue","cancelada"].includes(delivery.status))return "terminal";
 return ["collect","store_arrive"].includes(courierActionStage(delivery))||(courierActionStage(delivery)==="depart"&&!delivery.collected_at)?"coleta":"andamento";
}
export function paymentChipInfo(payment){
 const p=payment||{state:"unknown",method:"Não informada",amount:null};
 const method=String(p.method||"Não informada");
 const name=method.toLocaleLowerCase("pt-BR");
 const collect=p.state==="collect",paid=p.state==="paid";
 const card=pickupReminderType({state:"collect",method})==="card";
 const voucher=voucherMethod(method);
 const cash=/dinheiro|cash/.test(name);
 return {
  tone:p.state==="no_collect"?"paid":paid?"paid":collect?"collect":"unknown",
  label:p.state==="no_collect"?"Sem cobrança na entrega":paid?"Pago"+(name==="online"?" (Online)":""):collect
   ?card?(voucher?"Voucher na entrega":/pix/.test(name)?"Pix na maquininha":"Cartão na entrega"):cash?"Dinheiro na entrega":"A cobrar":"Pagamento a verificar",
  hint:p.state==="no_collect"?"Não cobrar o cliente":collect?(card?"Leve a maquininha":cash?"Leve o troco":method):paid?method:card?"Leve a maquininha · confirme pagamento com a loja":"Confira com a loja",
  value:p.amount!=null&&Number.isFinite(Number(p.amount))?money(p.amount):null,
  icon:p.state==="no_collect"?"✓":paid?"✓":card?"▤":cash?"R$":"!"
 };
}
function node(tag,cls,value){
 const e=document.createElement(tag);
 if(cls)e.className=cls;
 if(value!==undefined)e.textContent=String(value);
 return e;
}
export function compactPaymentChip(payment){
 const info=paymentChipInfo(payment);
 const box=node("div","compact-payment-chip compact-payment-"+info.tone);
 box.setAttribute("aria-label","Pagamento: "+info.label+(info.value?" "+info.value:""));
 box.append(node("span","compact-payment-icon",info.icon));
 const copy=node("div","compact-payment-copy");
 copy.append(node("strong","",info.label),node("small","",info.hint));
 if(info.value)copy.append(node("b","compact-payment-total",info.value));
 box.append(copy);
 return box;
}
export function safeFinishedToday(row,today){
 if(row?.status!=="entregue")return false;
 const t=row.finished_at||row.completed_at;
 if(!t)return false;
 const date=new Date(t);
 if(!Number.isFinite(date.getTime()))return false;
 const parts=new Intl.DateTimeFormat("en-CA",{timeZone:"America/Sao_Paulo",year:"numeric",month:"2-digit",day:"2-digit"}).formatToParts(date);
 const key=Object.fromEntries(parts.map(p=>[p.type,p.value]));
 return key.year+"-"+key.month+"-"+key.day===today;
}

export function readyOwnCountLabel(value){
 if(typeof value==="string"&&/^\d+$/.test(value))value=Number(value);
 if(!Number.isSafeInteger(value)||value<0)return "Pedidos prontos na loja · indisponível";
 return value===1?"1 pedido pronto na loja":value+" pedidos prontos na loja";
}
export function compactOrderMetrics(delivery,origin,now=Date.now()){
 const due=Date.parse(delivery?.deliver_by);
 const validNumber=v=>v!==null&&v!==undefined&&v!==""&&typeof v!=="boolean"&&Number.isFinite(Number(v));
 const point=p=>validNumber(p?.latitude)&&validNumber(p?.longitude)&&Math.abs(Number(p.latitude))<=90&&Math.abs(Number(p.longitude))<=180&&(Number(p.latitude)!==0||Number(p.longitude)!==0);
 let distance=null;
 if(point(delivery)&&point(origin)){
  const rad=Math.PI/180, a=Number(origin.latitude)*rad,b=Number(delivery.latitude)*rad;
  const h=Math.sin((b-a)/2)**2+Math.cos(a)*Math.cos(b)*Math.sin((Number(delivery.longitude)-Number(origin.longitude))*rad/2)**2;
  distance=6371*2*Math.asin(Math.sqrt(Math.min(1,Math.max(0,h))));
 }
 const fee=validNumber(delivery?.courier_payment)&&Number(delivery.courier_payment)>=0?money(delivery.courier_payment):"—";
 return {late:Number.isFinite(due)&&due<=now,deadline:Number.isFinite(due)?new Intl.DateTimeFormat("pt-BR",{hour:"2-digit",minute:"2-digit",timeZone:"America/Sao_Paulo"}).format(new Date(due)):"—",
 distance:distance===null?"—":new Intl.NumberFormat("pt-BR",{maximumFractionDigits:1}).format(distance)+" km",fee};
}
