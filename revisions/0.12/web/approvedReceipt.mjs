import {isKitchenJob,kitchenReceiptText} from './kitchenReceipt.mjs';
import {receiptContact} from './receiptContact.mjs';
import {scheduleInfo} from './scheduleInfo.mjs';
// Pitacco thermal receipt — one professional default for every establishment.
// The same plain-text output powers native Windows ESC/POS and browser printing.
// Keep all merchant data tenant-scoped at the caller. Never infer that a payment is paid.
const clean=value=>String(value??'').replace(/[\x00-\x1f\x7f]/g,' ').replace(/\s+/g,' ').trim();
const amount=value=>{
 if(typeof value==='number')return Number.isFinite(value)?value:0;
 const raw=clean(value).replace(/[^\d,.-]/g,'');
 const normalized=raw.includes(',')?raw.replace(/\./g,'').replace(',','.'):raw;
 const parsed=Number(normalized);
 return Number.isFinite(parsed)?parsed:0;
};
const cash=value=>amount(value).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const first=(...values)=>values.map(clean).find(Boolean)||'';
const wrap=(value,width)=>{
 const words=clean(value).split(' ').filter(Boolean),result=[];
 let current='';
 for(let word of words){
  while(word.length>width){
   if(current){result.push(current);current='';}
   result.push(word.slice(0,width));word=word.slice(width);
  }
  if(!word)continue;
  if(current&&current.length+1+word.length>width){result.push(current);current=word;}
  else current=current?current+' '+word:word;
 }
 if(current)result.push(current);
 return result;
};
const platformName=value=>{
 const origin=clean(value).toLowerCase().replace(/\s+/g,'');
 if(/^(99food|99-food|99_food|99)$/.test(origin))return '99Food';
 if(origin.includes('ifood'))return 'iFood';
 if(origin.includes('keeta'))return 'Keeta';
 if(/^(own|proprio|próprio|propria|própria|loja|cardapio|cardápio|web|direct|balcao|balcão|counter|site)$/.test(origin)||!origin)return 'Loja';
 return clean(value);
};
const deliveryAddress=value=>{
 if(typeof value==='string')return clean(value);
 if(!value||typeof value!=='object')return '';
 const street=first(value.street,value.street_name,value.logradouro,value.address,value.line1,value.rua);
 const number=first(value.number,value.numero);
 const unit=first(value.complement,value.complemento,value.line2);
 const district=first(value.neighborhood,value.bairro);
 const city=first(value.city,value.cidade);
 const state=first(value.state,value.uf);
 const zip=first(value.zip,value.zip_code,value.cep);
 const main=[street,number].filter(Boolean).join(', ');
 return [main,unit,district,[city,state].filter(Boolean).join('/'),zip].filter(Boolean).join(' - ');
};
const isPaid=receipt=>{
 const status=clean(receipt.payment_status||receipt.payment?.status).toLowerCase();
 return receipt.payment_confirmed===true||receipt.paid===true||receipt.is_paid===true||
 ['paid','approved','captured','confirmed','settled'].includes(status);
};
// Explicit voucher checkout methods represent collection, not prepaid coupons.
const voucherMethod=method=>/\b(voucher|vaucher|vale\s*(alimentacao|refeicao)|meal\s*voucher|food\s*voucher)\b/.test(clean(method).normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[_-]/g,' '));
const voucherLabel=method=>{
 const original=clean(method);
 if(original.includes(' / '))return original.split(' / ').map(voucherLabel).join(' / ');
 const normalized=original.toLowerCase().replace(/[_-]/g,' ');
 const brand=[[/\balelo\b/,'Alelo'],[/\bvr\b/,'VR'],[/\bsodexo\b/,'Sodexo'],[/\bpluxee\b/,'Pluxee'],[/\bticket\b/,'Ticket']].find(([pattern])=>pattern.test(normalized))?.[1];
 if(brand)return 'Voucher '+brand;
 const suffix=original.replace(/^(?:meal[_ -]voucher|food[_ -]voucher|voucher|vaucher|vale[ -]?(?:alimentação|alimentacao|refeição|refeicao))\s*[:_—–-]?\s*/i,'').trim();
 return suffix&&!/^(?:na entrega|on[_ ]delivery|entrega)$/i.test(suffix)?'Voucher '+suffix.slice(0,60):'Voucher';
};
const terminalReminder=method=>voucherMethod(method)||/cart[aã]o|cr[eé]dito|d[eé]bito|credit|debit|card|maquininha/i.test(method);
const nonDeliveryReceipt=receipt=>{
 const mode=[receipt.merchant_sale_mode,receipt.sale_mode,receipt.fulfillment_type,receipt.order_type,receipt.delivery_type,receipt.logistics,receipt.source,receipt.channel].map(clean).join(' ').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
 return /\b(balcao|mesa|comanda|counter|retirada|pickup|pick.up|takeaway|takeout|dine.in|presencial)\b/.test(mode);
};
// Use the authoritative logistics responsibility, never the marketplace name,
// payment method, address or delivery fee to infer who must deliver.
export function storeDeliveryAlert(receipt,opts={}){
 if(!receipt||opts.highlightStoreDelivery!==true||nonDeliveryReceipt(receipt))return false;
 const responsibility=first(receipt.logistics_provider,receipt.logistics).toLowerCase();
 return ['loja','merchant'].includes(responsibility);
}
const collectionAtDelivery=(receipt,method)=>{
 if(nonDeliveryReceipt(receipt))return false;
 const timing=clean(first(receipt.payment_timing,receipt.payment_when,receipt.payment_location,receipt.payment_channel)).toLowerCase();
 if(receipt.payment_on_delivery===true||receipt.collect_on_delivery===true)return true;
 if(receipt.payment_on_delivery===false||receipt.collect_on_delivery===false)return false;
 if(/entrega|delivery|cash.on.delivery|offline|on.arrival/.test(timing))return true;
 if(/dinheiro|cash|na entrega/.test(method.toLowerCase()))return true;
 const raw=clean(receipt.payment_method??(typeof receipt.payment==='string'?receipt.payment:receipt.payment?.method)??receipt.payment_type).toLowerCase();
 // Only the explicit Pitacco checkout identifiers imply collection by themselves.
 // Marketplace voucher labels alone do not establish offline payment.
 if(platformName(first(receipt.source,receipt.channel))==='Loja'&&/^(voucher_alelo|voucher_pluxee|voucher_sodexo|voucher_vr|voucher_ticket|cartao_entrega|cartao_credito|cartao_debito)$/.test(raw))return true;
 return false;
};

// Future multi-shop receipts carry a backend-owned snapshot. The renderer never
// authorizes a connection. Legacy jobs keep their original presentation.
export function marketplaceReceiptIdentity(job,opts={}){
 const r=job?.receipt||{};
 const platform=platformName(first(r.platform,r.marketplace,r.source,job?.platform,job?.source));
 const scoped=(platform==='iFood'||platform==='99Food')&&
  (r.marketplace_connection_id!=null||r.marketplace_identity!=null);
 if(!scoped)return {scoped:false,name:first(opts.storeName,r.store_name,r.company_name,r.store?.name),logoImage:opts.logoImage};
 const id=r.marketplace_connection_id,s=r.marketplace_identity;
 const valid=typeof id==='string'&&id.length>0&&id===s?.connection_id&&
  s?.provider===(platform==='iFood'?'ifood':'99food')&&typeof s?.name==='string'&&Boolean(clean(s.name));
 if(!valid)return {scoped:true,name:'',logoImage:null};
 const logo=opts.marketplaceLogo;
 const matched=typeof s.logo_revision==='string'&&s.logo_revision.length>0&&
  logo?.connectionId===id&&logo?.revision===s.logo_revision;
 return {scoped:true,name:clean(s.name),logoImage:matched?logo.image:null};
}

export function approvedReceipt(job,width=80,opts={}){
 if(isKitchenJob(job))return kitchenReceiptText(job,width);
 const r=job?.receipt;
 if(!r||typeof r!=='object')return null;
 const n=Number(width)===58?30:44;
 const lines=[],rule='-'.repeat(n),doubleRule='='.repeat(n);
 const add=value=>{
  if(value==null||value===''){lines.push('');return;}
  lines.push(...wrap(value,n));
 };
 const center=value=>{
  for(const text of wrap(value,n))lines.push(' '.repeat(Math.max(0,Math.floor((n-text.length)/2)))+text);
 };
 const pair=(label,value)=>{
  const left=clean(label),right=clean(value);
  if(left.length+right.length+1<=n){
   lines.push(left+' '.repeat(n-left.length-right.length)+right);
  }else{
   add(left);add('  '+right);
  }
 };
 const identity=marketplaceReceiptIdentity(job,opts),store=identity.name;
 if(store){center(store);if(!identity.scoped&&opts.showWhatsapp&&opts.whatsapp)center('WhatsApp: '+opts.whatsapp);}
 center('CUPOM NAO FISCAL');
 if(r.delivery_service==='priority'){lines.push(doubleRule);center('ENTREGA PRIORITARIA');lines.push(doubleRule);}
 const schedule=scheduleInfo(r);if(schedule){lines.push(doubleRule);center('PEDIDO AGENDADO');add('Modalidade: '+schedule.modality);add('Data/hora: '+schedule.when);if(schedule.release)add('Inicio do preparo: '+schedule.release);center('PRODUCAO CONFORME AGENDAMENTO');lines.push(doubleRule);}
 lines.push(rule);
 const platform=platformName(first(r.platform,r.marketplace,r.source,job.platform,job.source));
 const number=platform==='Loja'?
  first(r.display_number,r.order_number,r.number,r.display_id,r.external_order_number,job.order_id?.slice(0,8)):
  first(r.external_order_number,r.marketplace_order_number,r.original_order_number,r.order_number,r.display_number,r.number,job.order_id?.slice(0,8));
 const operation=first(r.fulfillment_type,r.order_type,r.delivery_type,r.logistics);
 const local=r.merchant_sale_mode==='mesa'&&Boolean(clean(r.local_service_label));
 center(local?'ATENDIMENTO LOCAL':r.merchant_sale_mode==='balcao'?'BALCAO':/retirada|pickup|balc[aã]o/i.test(operation)?'RETIRADA':'ENTREGA');
 if(local)center((r.local_service_kind==='comanda'?'COMANDA: ':'MESA: ')+clean(r.local_service_label));
 center(platform+' Nº '+(number||'Nao informado'));
 lines.push(doubleRule);
 if(storeDeliveryAlert(r,opts)){center('ATENCAO!');center('ENTREGA PELA LOJA');center('A LOJA E RESPONSAVEL');center('PELA ENTREGA');lines.push(doubleRule);}
 if(r.created_at||r.date||job.created_at)add('Criado em: '+first(r.created_at,r.date,job.created_at));
 add('Cliente: '+first(r.customer_name,r.customer?.name,typeof r.customer==='string'?r.customer:'','Nao informado'));
 const {phone,locator}=receiptContact(r);
 if(opts.phone!==false&&phone)add('Telefone: '+phone);
 if(locator)add('Localizador: '+locator);
 const address=deliveryAddress(r.address||r.delivery_address||r.customer?.address||r.delivery?.address);
 if(opts.address!==false&&address)add('Endereco: '+address);
 if(opts.address!==false&&r.reference)add('Referencia: '+clean(r.reference));
 const courier=first(r.delivery_provider,r.logistics_provider,r.fulfillment_provider);
 if(courier)add('Entrega por: '+courier);
 lines.push(rule);
 add('ITENS');
 lines.push(rule);
 for(const item of Array.isArray(r.items)?r.items:[]){
  if(!item||typeof item!=='object')continue;
  const qty=amount(item.quantity??item.qty??1)||1;
  const name=first(item.name,item.title,'Produto');
  const total=item.total??item.total_price??item.price_total??(item.unit_total!=null?amount(item.unit_total)*qty:null);
  if(total!=null)pair(qty+' x '+name,cash(total));
  else add(qty+' x '+name);
  const options=[
   ...(Array.isArray(item.options)?item.options:[]),
   ...(Array.isArray(item.complements)?item.complements:[]),
   ...(Array.isArray(item.additions)?item.additions:[]),
   ...(Array.isArray(item.modifiers)?item.modifiers:[])
  ];
  if(opts.complements!==false)for(const option of options){
   const mod=typeof option==='string'?{name:option,quantity:1}:option;
   if(!mod||typeof mod!=='object')continue;
   const modName=first(mod.name,mod.title,mod.label,mod.option?.name);
   if(modName){
    const fraction=mod.group==='Sabor'&&Number.isInteger(mod.numerator)&&Number.isInteger(mod.denominator)&&mod.numerator>0&&mod.denominator>=mod.numerator;
    const pizzaSize=mod.group==='Tamanho'&&(Array.isArray(item.modifiers)&&item.modifiers.some(x=>x?.group==='Sabor'&&Number.isInteger(x.denominator)));
    const pizzaExtra=['Borda','Massa','Adicional'].includes(mod.group)&&(Array.isArray(item.modifiers)&&item.modifiers.some(x=>x?.group==='Sabor'&&Number.isInteger(x.denominator)));
    const description=fraction?'Sabor '+mod.numerator+'/'+mod.denominator+': '+modName:pizzaSize||pizzaExtra?mod.group+': '+modName:'  '+(amount(mod.quantity??mod.qty??1)||1)+'x '+modName;
    const price=mod.total??mod.total_price??mod.price;
    if(price!=null&&!fraction&&!pizzaSize&&!pizzaExtra)pair(description,cash(price));
    else add(description);
   }
   for(const nested of Array.isArray(mod.options)?mod.options:[]){
    const child=typeof nested==='string'?{name:nested}:nested;
    if(child&&typeof child==='object'){
     const childName=first(child.name,child.title,child.label);
     if(childName){
      const fraction=mod.group==='Combo'&&child.group==='Sabor'&&Number.isInteger(child.numerator)&&Number.isInteger(child.denominator)&&child.numerator>0&&child.denominator>=child.numerator;
      const label=fraction?'Sabor '+child.numerator+'/'+child.denominator+': '+childName:mod.group==='Combo'&&['Tamanho','Borda','Massa','Adicional'].includes(child.group)?child.group+': '+childName:(amount(child.quantity??child.qty??1)||1)+'x '+childName;
      add('    '+label);
     }
    }
   }
  }
  if(opts.notes!==false&&item.notes)add('Obs: '+clean(item.notes));
  add();
 }
 if(opts.notes!==false&&r.notes){add('OBSERVACOES: '+clean(r.notes));add();}
 lines.push(rule);
 if(r.subtotal!=null)pair('Subtotal:',cash(r.subtotal));
 if(!local&&r.delivery_fee!=null)pair('Valor da entrega:',cash(r.delivery_fee));
 if(r.service_fee!=null)pair('Taxa de servico:',cash(r.service_fee));
 if(r.discount!=null)pair('Desconto:','-'+cash(Math.abs(amount(r.discount))));
 const adjustment=Number(r.payment_price?.adjustment_cents);
 if(Number.isFinite(adjustment)&&adjustment!==0)pair(adjustment>0?'Acréscimo pagamento:':'Desconto pagamento:',(adjustment<0?'-':'+')+cash(Math.abs(adjustment)/100));
 const total=amount(r.total??r.total_amount);
 const nativeBasis=r.source==='99food'&&r.environment==='production'&&r.logistics==='marketplace'&&r.provider_merchant_rule_basis_kind==='products_minus_item_and_delivery_discounts_minus_store_freight';
 lines.push(doubleRule);
 if(nativeBasis){
  if(r.delivery_fee_discount!=null)pair('Desconto no frete:','-'+cash(amount(r.delivery_fee_discount)));
  if(r.provider_store_charged_delivery!=null)pair('Frete da loja:','-'+cash(amount(r.provider_store_charged_delivery)));
  pair('BASE CALCULADA:',cash(r.provider_merchant_rule_basis));
  if(r.provider_customer_total_unknown===true)add('Total cliente: nao informado pela 99Food');
  else if(r.provider_customer_total!=null)pair('TOTAL CLIENTE:',cash(r.provider_customer_total));
 }else pair('TOTAL:',cash(total));
 lines.push(doubleRule);
 const rawMethod=r.payment_method??(typeof r.payment==='string'?r.payment:r.payment?.method)??r.payment_type;
 const method=local&&rawMethod==='a_definir'?'No caixa':voucherMethod(rawMethod)?voucherLabel(rawMethod):first(rawMethod,'Nao informado');
 add('Forma de pagamento: '+method);
 if(isPaid(r)||r.courier_collection?.received===true){
  const online=r.payment_online===true||r.paid_online===true||
   /online|gateway|marketplace|pré.pago|prepaid/i.test(first(r.payment_timing,r.payment_when,r.payment_channel));
  add(online?'*** PAGO ONLINE ***':'*** PEDIDO PAGO ***');
  if(!nonDeliveryReceipt(r))add('NAO COBRAR NA ENTREGA');
 }else if(local){
  center('PAGAMENTO NO CAIXA');
 }else if(collectionAtDelivery(r,method)){
  lines.push(doubleRule);
  center('COBRAR NA ENTREGA');
  pair('Valor a cobrar:',cash(r.amount_to_collect??r.amount_due??total));
  if(/dinheiro|cash/i.test(method)){
   const given=amount(r.change_for??r.cash_given??r.troco_para);
   if(given>0){
    pair('Troco para:',cash(given));
    pair('TROCO:',cash(Math.max(0,given-amount(r.amount_to_collect??r.amount_due??total))));
   }
  }else if(terminalReminder(method))center('LEVAR MAQUININHA');
  lines.push(doubleRule);
 }else{
  center('PAGAMENTO A CONFERIR');
  add('Nao marcar como pago sem confirmacao.');
 }
 add();
 center('Impresso por Pitacco');
 center('Gestao de Delivery');
 add();
 return lines.join('\n');
}

export {clean,amount,cash,first,platformName,deliveryAddress,isPaid,collectionAtDelivery,voucherMethod,voucherLabel,terminalReminder,nonDeliveryReceipt};
