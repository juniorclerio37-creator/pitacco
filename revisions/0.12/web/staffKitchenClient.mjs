// Never access raw orders or finance tables from this workspace.
export async function readStaffKitchen(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_kitchen_orders',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Resposta da cozinha indisponível.');
 return data.filter(row=>row&&typeof row.id==='string'&&typeof row.number==='string'&&['preparing','ready'].includes(row.stage)&&Array.isArray(row.items));
}
export async function markStaffKitchenReady(client,storeId,row){
 if(row?.stage!=='preparing'||row.can_mark_ready!==true||typeof row.id!=='string')throw Error('Ação indisponível.');
 const {error}=await client.rpc('pitacco_staff_mark_own_ready',{p_store:storeId,p_order:row.id});
 if(error)throw error;
}

export async function readStaffHistory(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_order_history',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Histórico indisponível.');
 return data.filter(row=>row&&typeof row.id==='string'&&typeof row.number==='string'&&
 ['cancelled','rejected','accepted'].includes(row.status)&&
 (row.status!=='accepted'||row.stage==='completed')).map(row=>({
 id:row.id,number:row.number,source:row.source,status:row.status,stage:row.stage,created_at:row.created_at,...(row.can_reprint===true?{can_reprint:true}:{})
 }));
}

export async function cancelStaffOrder(client,storeId,row,reason){
 const clean=String(reason??'').trim();
 if(row?.can_cancel!==true||row.source!=='proprio'||typeof row.id!=='string'||clean.length<3||clean.length>240)throw Error('Cancelamento indisponível.');
 const {error}=await client.rpc('pitacco_staff_cancel_order',{p_store:storeId,p_order:row.id,p_reason:clean});
 if(error)throw error;
}

export async function readStaffDeliveries(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_delivery_board',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Entregas indisponíveis.');
 return data.filter(row=>row&&typeof row.id==='string'&&typeof row.number==='string'&&typeof row.status==='string'&&!['entregue','cancelada'].includes(row.status)).map(row=>({
 id:row.id,order_id:row.order_id,number:row.number,status:row.status,source:row.source,provider:row.provider,assigned:row.assigned===true,updated_at:row.updated_at,...(row.can_dispatch===true?{can_dispatch:true,courier_id:row.courier_id||null,hold:row.hold===true}:{})
 }));
}

export const staffReadModules=[
 {id:'catalog.view',label:'Cardápio',fields:['id','name','price','active']},
 {id:'inventory.view',label:'Estoque',fields:['id','name','unit','balance','minimum']},
 {id:'customers.view',label:'Clientes',fields:['id','name','phone']},
 {id:'reports.view',label:'Relatórios de vendas',fields:['id','day','orders','gross']},
 {id:'cash.view',label:'Caixa',fields:['id','day','entries','amount']},
 {id:'finance.view',label:'Financeiro',fields:['id','metric','entries','amount']},
 {id:'cash.manage',label:'Receber na retirada',fields:['id','number','amount']},
 {id:'couriers.manage',label:'Entregadores',fields:['id','name','active','available']},
 {id:'orders.create',label:'Novo pedido',fields:['id','name','price','option_groups']},
 {id:'store.settings',label:'Funcionamento',fields:['id','name','paused','revision','accepts_scheduled']},
 {id:'customers.manage',label:'Observações de clientes',fields:['id','name','phone','note','revision']},
 {id:'loyalty.manage',label:'Fideliza+',fields:['id','name','title','active']},
 {id:'integrations.manage',label:'Integrações',fields:['id','name','kind','state','can_withdraw']},
 {id:'staff.manage',label:'Funcionários',fields:['id','name','revision','active']}
];
export async function readStaffModule(client,storeId,moduleId,offset,signal){
 const module=staffReadModules.find(m=>m.id===moduleId);
 if(!module||!Number.isInteger(offset)||offset<0||offset>1000000)throw Error('Consulta indisponível.');
 const {data,error}=await client.rpc('pitacco_staff_read_module',{p_store:storeId,p_module:moduleId,p_offset:offset}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Resposta indisponível.');
 return data.filter(row=>row&&typeof row.id==='string').map(row=>Object.fromEntries(module.fields.map(k=>[k,row[k]])));
}

export async function registerStaffStockMovement(client,storeId,ingredientId,attempt,quantity,reason){
 const value=Number(quantity),clean=String(reason??'').trim();
 if(!attempt||!ingredientId||!Number.isFinite(value)||value===0||Math.abs(value)>1000000||Math.abs(value*1000-Math.round(value*1000))>1e-6||clean.length<3||clean.length>240)throw Error('Movimentação inválida.');
 const {error}=await client.rpc('pitacco_staff_stock_movement',{p_store:storeId,p_ingredient:ingredientId,p_attempt:attempt,p_quantity:value,p_reason:clean});
 if(error)throw error;
}

export async function decideStaffOrder(client,storeId,row,decision,reason=''){
 const clean=String(reason??'').trim();
 if(row?.source!=='proprio'||typeof row.id!=='string'||row.status!=='pending'||
 (decision==='accept'?row.can_accept!==true:decision==='reject'?row.can_reject!==true||clean.length<3||clean.length>240:true))
 throw Error('Decisão indisponível.');
 const {error}=await client.rpc('pitacco_staff_decide_order',{p_store:storeId,p_order:row.id,p_decision:decision,p_reason:clean||null});
 if(error)throw error;
}

export async function reprintStaffOrder(client,storeId,row,request,reason){
 const clean=String(reason??'').trim();
 if(row?.can_reprint!==true||row.source!=='proprio'||row.status!=='accepted'||typeof row.id!=='string'||!request||clean.length<5||clean.length>240)throw Error('Reimpressão indisponível.');
 const {error}=await client.rpc('pitacco_staff_reprint_order',{p_store:storeId,p_order:row.id,p_request:request,p_reason:clean});
 if(error)throw error;
}

export async function readStaffDispatchCouriers(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_dispatch_couriers',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Entregadores indisponíveis.');
 return data.filter(c=>typeof c?.id==='string'&&typeof c.name==='string').map(c=>({id:c.id,name:c.name}));
}
export async function staffDispatchAction(client,storeId,row,action,newCourier,confirm=false){
 if(row?.can_dispatch!==true||row.source!=='proprio'||row.provider!=='loja'||!['assign','reassign','remove','resume'].includes(action)||typeof row.id!=='string')throw Error('Entrega indisponível.');
 if(['assign','reassign'].includes(action)?!newCourier:!!newCourier)throw Error('Entregador inválido.');
 const {error}=await client.rpc('pitacco_staff_dispatch_action',{p_store:storeId,p_delivery:row.id,p_expected:row.courier_id||null,p_new:newCourier||null,p_action:action,p_confirm:confirm===true});
 if(error)throw error;
}

export async function setStaffProductVisibility(client,storeId,row,active){
 if(typeof row?.id!=='string'||typeof row.active!=='boolean'||typeof active!=='boolean')throw Error('Produto indisponível.');
 const {error}=await client.rpc('pitacco_staff_product_visibility',{p_store:storeId,p_product:row.id,p_expected:row.active,p_active:active});
 if(error)throw error;
}
export async function recordStaffExpense(client,storeId,attempt,description,amount){
 const clean=String(description??'').trim(),value=Number(amount);
 if(!attempt||clean.length<3||clean.length>240||!Number.isFinite(value)||value<=0||value>1000000||Math.abs(value*100-Math.round(value*100))>1e-6)throw Error('Despesa inválida.');
 const {error}=await client.rpc('pitacco_staff_record_expense',{p_store:storeId,p_attempt:attempt,p_description:clean,p_amount:value});
 if(error)throw error;
}

export async function confirmStaffCash(client,storeId,row,attempt,reference){
 const clean=String(reference??'').trim(),amount=Number(row?.amount);
 if(typeof row?.id!=='string'||!attempt||!Number.isFinite(amount)||amount<=0||clean.length<5||clean.length>240)throw Error('Recebimento inválido.');
 const {error}=await client.rpc('pitacco_staff_confirm_cash',{p_store:storeId,p_order:row.id,p_attempt:attempt,p_amount:amount,p_reference:clean});
 if(error)throw error;
}
export async function renameStaffCourier(client,storeId,row,name){
 const clean=String(name??'').trim();
 if(typeof row?.id!=='string'||typeof row.name!=='string'||clean.length<2||clean.length>120)throw Error('Nome inválido.');
 const {error}=await client.rpc('pitacco_staff_courier_rename',{p_store:storeId,p_courier:row.id,p_expected:row.name,p_name:clean});
 if(error)throw error;
}

export async function createStaffPickup(client,storeId,request,product,quantity,customer,phone,notes){
 const qty=Number(quantity),name=String(customer??'').trim(),tel=String(phone??'').replace(/[^0-9]/g,''),note=String(notes??'').trim();
 if(!request||!product||!Number.isInteger(qty)||qty<1||qty>20||name.length<2||name.length>120||!(/^[0-9]{10,13}$/).test(tel)||note.length>240)throw Error('Dados inválidos.');
 const {data,error}=await client.rpc('pitacco_staff_create_pickup',{p_store:storeId,p_request:request,p_product:product,p_quantity:qty,p_customer:name,p_phone:tel,p_notes:note});
 if(error)throw error;
 if(typeof data!=='string')throw Error('Pedido não confirmado.');
 return data;
}
export async function pauseStaffStore(client,storeId,row,paused){
 if(!Number.isInteger(row?.revision)||typeof paused!=='boolean')throw Error('Configuração inválida.');
 const {error}=await client.rpc('pitacco_staff_pause_store',{p_store:storeId,p_expected:row.revision,p_paused:paused});
 if(error)throw error;
}

export async function saveStaffCustomerNote(client,storeId,row,note){
 const clean=String(note??'').trim();
 if(!/^[0-9]{10,11}$/.test(row?.phone||'')||!Number.isInteger(row.revision)||clean.length>240)throw Error('Observação inválida.');
 const {error}=await client.rpc('pitacco_staff_save_customer_note',{p_store:storeId,p_phone:row.phone,p_expected:row.revision,p_note:clean});if(error)throw error;
}
export async function suspendStaffCoupon(client,storeId,row){
 if(typeof row?.id!=='string'||row.active!==true)throw Error('Cupom indisponível.');
 const {error}=await client.rpc('pitacco_staff_suspend_coupon',{p_store:storeId,p_coupon:row.id});if(error)throw error;
}

export async function withdrawStaffIfoodRequest(client,storeId,row){
 if(row?.kind!=='ifood_request'||row.state!=='pending'||row.can_withdraw!==true||typeof row.id!=='string')throw Error('Solicitação indisponível.');
 const {error}=await client.rpc('pitacco_staff_withdraw_ifood_request',{p_store:storeId,p_request:row.id});if(error)throw error;
}
export async function revokeOperationalStaff(client,storeId,row){
 if(row?.active!==true||typeof row.id!=='string'||!Number.isSafeInteger(row.revision)||row.revision<1)throw Error('Perfil indisponível.');
 const {error}=await client.rpc('pitacco_staff_revoke_operational',{p_store:storeId,p_proposal:row.id,p_revision:row.revision});if(error)throw error;
}

export function normalizeStaffCart(items){
 if(!Array.isArray(items)||items.length<1||items.length>20)throw Error('Selecione de 1 a 20 produtos.');
 const seen=new Set();let units=0;
 const normalized=items.map(row=>{
  const product_id=String(row?.id??row?.product_id??''),quantity=Number(row?.quantity),raw=row?.options??[];
  if(!Array.isArray(raw)||raw.length>100||raw.some(x=>typeof x!=='string'||!x)||new Set(raw).size!==raw.length)throw Error('Complementos inválidos.');
  const options=[...raw].sort(),key=JSON.stringify([product_id,options]);
  if(!product_id||seen.has(key)||!Number.isInteger(quantity)||quantity<1||quantity>20)throw Error('Produto ou quantidade inválida.');
  seen.add(key);units+=quantity;return {product_id,quantity,...(options.length?{options}:{})};
 });
 if(units>100)throw Error('Limite de 100 unidades por pedido.');
 return normalized.sort((a,b)=>a.product_id.localeCompare(b.product_id)||JSON.stringify(a.options??[]).localeCompare(JSON.stringify(b.options??[])));
}
export async function createStaffPickupCart(client,storeId,request,items,customer,phone,notes){
 const normalized=normalizeStaffCart(items),name=String(customer??'').trim(),tel=String(phone??'').replace(/[^0-9]/g,''),note=String(notes??'').trim();
 if(!request||name.length<2||name.length>120||!(/^[0-9]{10,13}$/).test(tel)||note.length>240)throw Error('Dados inválidos.');
 const {data,error}=await client.rpc('pitacco_staff_create_pickup_cart',{p_store:storeId,p_request:request,p_items:normalized,p_customer:name,p_phone:tel,p_notes:note});
 if(error)throw error;
 if(typeof data!=='string')throw Error('Pedido não confirmado.');
 return data;
}

export function staffVariant(row,chosen=[]){
 if(!row||!Array.isArray(row.option_groups)||!Array.isArray(chosen)||new Set(chosen).size!==chosen.length)throw Error('Produto indisponível.');
 const allowed=new Map();
 for(const group of row.option_groups){
  if(!Array.isArray(group.options))throw Error('Complementos indisponíveis.');
  const count=group.options.filter(o=>chosen.includes(o.id)).length;
  if(count<Number(group.min)||count>Number(group.max))throw Error('Confira a quantidade de escolhas em '+group.name+'.');
  for(const o of group.options)allowed.set(o.id,o);
 }
 if(chosen.some(id=>!allowed.has(id)))throw Error('Complemento indisponível.');
 const options=[...chosen].sort(),price=Number(row.price)+options.reduce((n,id)=>n+Number(allowed.get(id).price),0);
 if(!Number.isFinite(price)||price<0)throw Error('Preço indisponível.');
 return {key:JSON.stringify([row.id,options]),id:row.id,name:row.name,price,options,names:options.map(id=>allowed.get(id).name),quantity:1};
}

export async function createStaffCashPickup(client,storeId,request,items,customer,phone,notes,timing,expectedCents){
 const normalized=normalizeStaffCart(items),name=String(customer??'').trim(),tel=String(phone??'').replace(/[^0-9]/g,''),note=String(notes??'').trim();
 if(!request||name.length<2||name.length>120||!(/^[0-9]{10,13}$/).test(tel)||note.length>240||!['now','later'].includes(timing)||!Number.isSafeInteger(expectedCents)||expectedCents<1||expectedCents>1000000)throw Error('Dados inválidos.');
 const {data,error}=await client.rpc('pitacco_staff_create_cash_pickup',{p_store:storeId,p_request:request,p_items:normalized,p_customer:name,p_phone:tel,p_notes:note,p_timing:timing,p_expected_cents:expectedCents});
 if(error)throw error;
 if(typeof data!=='string')throw Error('Pedido não confirmado.');
 return data;
}

export async function createStaffCashCounter(client,storeId,request,items,customer,phone,notes,noCustomer,expectedCents){
 const normalized=normalizeStaffCart(items),name=String(customer??'').trim(),tel=String(phone??'').replace(/[^0-9]/g,''),note=String(notes??'').trim();
 if(!request||typeof noCustomer!=='boolean'||(noCustomer?(name!==''||String(phone??'').trim()!==''):(name.length<2||name.length>120||!(/^[0-9]{10,13}$/).test(tel)))||note.length>240||!Number.isSafeInteger(expectedCents)||expectedCents<1||expectedCents>1000000)throw Error('Dados inválidos.');
 const {data,error}=await client.rpc('pitacco_staff_create_cash_counter',{p_store:storeId,p_request:request,p_items:normalized,p_customer:name,p_phone:tel,p_notes:note,p_no_customer:noCustomer,p_expected_cents:expectedCents});
 if(error)throw error;
 if(typeof data!=='string')throw Error('Pedido não confirmado.');
 return data;
}

export const staffCounterPaymentLabels=Object.freeze({"dinheiro":"Dinheiro","cartao_credito":"Cartão de crédito","cartao_debito":"Cartão de débito","pix_manual":"Pix manual","pix_maquininha":"Pix na maquininha","voucher_alelo":"Alelo","voucher_pluxee":"Pluxee / Sodexo","voucher_vr":"VR","voucher_ticket":"Ticket"});
export async function readStaffCounterPayments(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_counter_payment_options',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data)||data.some(x=>!Object.hasOwn(staffCounterPaymentLabels,x?.method)||!Number.isSafeInteger(x.adjustment_bps)||x.adjustment_bps< -9999||x.adjustment_bps>10000||!Number.isSafeInteger(x.revision)||x.revision<0||(x.adjustment_bps!==0&&x.revision===0)))throw Error('Formas de pagamento indisponíveis.');
 return data;
}
export function staffCounterTotal(subtotal,rule){
 if(!Number.isSafeInteger(subtotal)||subtotal<1||subtotal>1000000||!rule||!Number.isSafeInteger(rule.adjustment_bps))throw Error('Confira o valor.');
 const total=subtotal+Math.sign(rule.adjustment_bps)*Math.round(subtotal*Math.abs(rule.adjustment_bps)/10000);
 if(!Number.isSafeInteger(total)||total<1||total>1000000)throw Error('Valor final fora do limite.');
 return total;
}
export async function createStaffAnonymousCounter(client,storeId,request,items,notes,method,expectedCents,revision){
 const normalized=normalizeStaffCart(items),note=String(notes??'').trim();
 if(!request||note.length>240||!Object.hasOwn(staffCounterPaymentLabels,method)||!Number.isSafeInteger(expectedCents)||expectedCents<1||expectedCents>1000000||!Number.isSafeInteger(revision)||revision<0)throw Error('Dados inválidos.');
 const {data,error}=await client.rpc('pitacco_staff_create_anonymous_counter',{p_store:storeId,p_request:request,p_items:normalized,p_notes:note,p_payment:method,p_expected_cents:expectedCents,p_price_revision:revision});
 if(error)throw error;
 if(typeof data!=='string')throw Error('Pedido não confirmado.');
 return data;
}
