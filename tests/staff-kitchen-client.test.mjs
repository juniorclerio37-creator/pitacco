import {test} from 'node:test';import assert from 'node:assert/strict';
import {readStaffKitchen,markStaffKitchenReady,readStaffHistory,cancelStaffOrder,readStaffDeliveries,readStaffModule,decideStaffOrder,reprintStaffOrder,staffDispatchAction,setStaffProductVisibility,recordStaffExpense,confirmStaffCash,renameStaffCourier,createStaffPickup,createStaffPickupCart,normalizeStaffCart,pauseStaffStore,saveStaffCustomerNote,suspendStaffCoupon,withdrawStaffIfoodRequest,revokeOperationalStaff} from '../revisions/0.12/web/staffKitchenClient.mjs';
test('staff kitchen uses restricted RPCs only',async()=>{
 const calls=[];const row={id:'o',number:'A1',stage:'preparing',items:[],can_mark_ready:true};
 const client={rpc(name,args){calls.push([name,args]);return name==='pitacco_staff_kitchen_orders'?{abortSignal:async()=>({data:[row],error:null})}:Promise.resolve({error:null})},from(){throw Error('raw table access forbidden')}};
 assert.deepEqual(await readStaffKitchen(client,'s',new AbortController().signal),[row]);
 await assert.rejects(markStaffKitchenReady(client,'s',{...row,can_mark_ready:false}),/indisponível/);
 await markStaffKitchenReady(client,'s',row);
 assert.deepEqual(calls,[['pitacco_staff_kitchen_orders',{p_store:'s'}],['pitacco_staff_mark_own_ready',{p_store:'s',p_order:'o'}]]);
});
test('revoked access is propagated without fallback',async()=>{
 const client={rpc(){return {abortSignal:async()=>({error:Error('revoked')})}}};
 await assert.rejects(readStaffKitchen(client,'s',new AbortController().signal),/revoked/);
});

test('history uses a dedicated RPC and projects only permitted fields',async()=>{
 const client={rpc(name,args){assert.equal(name,'pitacco_staff_order_history');assert.deepEqual(args,{p_store:'s'});return {abortSignal:async()=>({data:[{id:'h',number:'1',source:'proprio',status:'cancelled',stage:'preparing',created_at:'2026-12-03',phone:'secret'},{id:'x',number:'2',status:'accepted',stage:'preparing'}]})}},from(){throw Error('raw table access forbidden')}};
 const rows=await readStaffHistory(client,'s',new AbortController().signal);
 assert.equal(rows.length,1);assert.equal(Object.hasOwn(rows[0],'phone'),false);
});

test('staff cancellation uses dedicated RPC and requires explicit capability and reason',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};const row={id:'o',source:'proprio',can_cancel:true};await assert.rejects(cancelStaffOrder(client,'s',{...row,can_cancel:false},'Motivo'));await assert.rejects(cancelStaffOrder(client,'s',{...row,source:'ifood'},'Motivo'));await assert.rejects(cancelStaffOrder(client,'s',row,'x'));await cancelStaffOrder(client,'s',row,'Cliente solicitou');assert.deepEqual(calls,[['pitacco_staff_cancel_order',{p_store:'s',p_order:'o',p_reason:'Cliente solicitou'}]]);});

test('dispatch reads only its dedicated projection and never raw tables',async()=>{
 const client={rpc(name,args){assert.equal(name,'pitacco_staff_delivery_board');assert.deepEqual(args,{p_store:'s'});return {abortSignal:async()=>({data:[{id:'d',number:'10',status:'pendente',assigned:false,address:'secret'},{id:'x',number:'11',status:'cancelada'}]})}},from(){throw Error('raw access forbidden')}};
 const rows=await readStaffDeliveries(client,'s',new AbortController().signal);
 assert.equal(rows.length,1);assert.equal(rows[0].assigned,false);assert.equal(Object.hasOwn(rows[0],'address'),false);
});

test('read-only modules send explicit scope and redact unexpected fields',async()=>{
 const calls=[];const client={rpc(name,args){calls.push([name,args]);return {abortSignal:async()=>({data:[{id:'p',name:'Item',price:20,active:true,cost:9,phone:'private'}]})}},from(){throw Error('raw access forbidden')}};
 const rows=await readStaffModule(client,'s','catalog.view',50,new AbortController().signal);
 assert.deepEqual(rows,[{id:'p',name:'Item',price:20,active:true}]);
 await assert.rejects(readStaffModule(client,'s','unknown.permission',0,new AbortController().signal));
 assert.deepEqual(calls,[['pitacco_staff_read_module',{p_store:'s',p_module:'catalog.view',p_offset:50}]]);
});

test('staff acceptance uses dedicated RPC; reject requires reason',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};const row={id:'o',source:'proprio',status:'pending',can_accept:true,can_reject:true};await assert.rejects(decideStaffOrder(client,'s',row,'reject','x'));await assert.rejects(decideStaffOrder(client,'s',{...row,source:'ifood'},'accept'));await decideStaffOrder(client,'s',row,'accept');await decideStaffOrder(client,'s',row,'reject','Indisponível');assert.deepEqual(calls,[['pitacco_staff_decide_order',{p_store:'s',p_order:'o',p_decision:'accept',p_reason:null}],['pitacco_staff_decide_order',{p_store:'s',p_order:'o',p_decision:'reject',p_reason:'Indisponível'}]]);});

test('staff reprint only requests existing queue',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};const row={id:'o',source:'proprio',status:'accepted',can_reprint:true};await assert.rejects(reprintStaffOrder(client,'s',row,'id','x'));await assert.rejects(reprintStaffOrder(client,'s',{...row,can_reprint:false},'id','Segunda via'));await reprintStaffOrder(client,'s',row,'id','Segunda via');assert.deepEqual(calls,[['pitacco_staff_reprint_order',{p_store:'s',p_order:'o',p_request:'id',p_reason:'Segunda via'}]]);});

test('dispatch action uses expected courier and explicit confirmation',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};const row={id:'d',source:'proprio',provider:'loja',can_dispatch:true,courier_id:'old'};await assert.rejects(staffDispatchAction(client,'s',{...row,provider:'marketplace'},'remove',null));await staffDispatchAction(client,'s',row,'reassign','new',true);assert.deepEqual(calls,[['pitacco_staff_dispatch_action',{p_store:'s',p_delivery:'d',p_expected:'old',p_new:'new',p_action:'reassign',p_confirm:true}]]);});

test('catalog toggle and expense entry use only dedicated mutations',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};await setStaffProductVisibility(client,'s',{id:'p',active:true},false);await recordStaffExpense(client,'s','a','Insumos',12.5);await assert.rejects(recordStaffExpense(client,'s','a','Insumos',-1));assert.deepEqual(calls,[['pitacco_staff_product_visibility',{p_store:'s',p_product:'p',p_expected:true,p_active:false}],['pitacco_staff_record_expense',{p_store:'s',p_attempt:'a',p_description:'Insumos',p_amount:12.5}]]);});

test('manual cash and name editing use only scoped RPCs',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};await confirmStaffCash(client,'s',{id:'o',amount:20},'a','Retirada presencial');await renameStaffCourier(client,'s',{id:'c',name:'Antigo'},'Novo');assert.deepEqual(calls,[['pitacco_staff_confirm_cash',{p_store:'s',p_order:'o',p_attempt:'a',p_amount:20,p_reference:'Retirada presencial'}],['pitacco_staff_courier_rename',{p_store:'s',p_courier:'c',p_expected:'Antigo',p_name:'Novo'}]]);});

test('creation never sends a client price and store pause sends revision',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {data:'o',error:null}}};await createStaffPickup(client,'s','a','p',2,'Cliente','21999990001','');await pauseStaffStore(client,'s',{revision:3},true);assert.deepEqual(calls,[['pitacco_staff_create_pickup',{p_store:'s',p_request:'a',p_product:'p',p_quantity:2,p_customer:'Cliente',p_phone:'21999990001',p_notes:''}],['pitacco_staff_pause_store',{p_store:'s',p_expected:3,p_paused:true}]]);});

test('customer notes and public coupon suspension use dedicated RPCs',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};await saveStaffCustomerNote(client,'s',{phone:'21999990001',revision:0},'Preferência de atendimento');await suspendStaffCoupon(client,'s',{id:'c',active:true});await assert.rejects(suspendStaffCoupon(client,'s',{id:'c',active:false}));assert.deepEqual(calls,[['pitacco_staff_save_customer_note',{p_store:'s',p_phone:'21999990001',p_expected:0,p_note:'Preferência de atendimento'}],['pitacco_staff_suspend_coupon',{p_store:'s',p_coupon:'c'}]]);});

test('integration withdrawal and operational revocation are limited to dedicated RPCs',async()=>{const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {error:null}}};await assert.rejects(withdrawStaffIfoodRequest(client,'s',{id:'r',kind:'ifood_request',state:'awaiting',can_withdraw:false}));await withdrawStaffIfoodRequest(client,'s',{id:'r',kind:'ifood_request',state:'pending',can_withdraw:true});await revokeOperationalStaff(client,'s',{id:'p',revision:2,active:true});assert.deepEqual(calls,[['pitacco_staff_withdraw_ifood_request',{p_store:'s',p_request:'r'}],['pitacco_staff_revoke_operational',{p_store:'s',p_proposal:'p',p_revision:2}]]);});

test('staff cart strips client prices and normalizes order for idempotency',async()=>{
 const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {data:'o',error:null}}};
 await createStaffPickupCart(client,'s','r',[{id:'b',quantity:2,price:0},{id:'a',quantity:1,price:999}],'Cliente','21999990001','');
 assert.deepEqual(calls,[['pitacco_staff_create_pickup_cart',{p_store:'s',p_request:'r',p_items:[{product_id:'a',quantity:1},{product_id:'b',quantity:2}],p_customer:'Cliente',p_phone:'21999990001',p_notes:''}]]);
 assert.throws(()=>normalizeStaffCart([{id:'a',quantity:1},{id:'a',quantity:2}]));
 assert.throws(()=>normalizeStaffCart([{id:'a',quantity:21}]));
});

test('ordinary variants remain distinct and do not transmit prices',async()=>{const {staffVariant}=await import('../revisions/0.12/web/staffKitchenClient.mjs');const p={id:'p',name:'Açaí',price:20,option_groups:[{id:'g',name:'Adicionais',min:1,max:1,options:[{id:'a',name:'Morango',price:2},{id:'b',name:'Leite',price:3}]}]};assert.throws(()=>staffVariant(p,[]));assert.throws(()=>staffVariant(p,['a','b']));const a=staffVariant(p,['a']),b=staffVariant(p,['b']);assert.notEqual(a.key,b.key);assert.equal(a.price,22);assert.deepEqual(normalizeStaffCart([b,a]),[{product_id:'p',quantity:1,options:['a']},{product_id:'p',quantity:1,options:['b']}]);assert.throws(()=>normalizeStaffCart([a,a]));});
