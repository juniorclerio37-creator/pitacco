import test from 'node:test';
import assert from 'node:assert/strict';
import {loadMarketplaceReceiptLogo,loadMarketplaceOrderReceiptLogo} from '../marketplaceReceiptLogo.mjs';
import {manualCopyJob,sendManualCopy} from '../mobileManualCopy.mjs';
const order={id:'order',store_id:'store',source:'99food',status:'accepted',receipt:{items:[{name:'açaí'}],marketplace_connection_id:'connection',marketplace_identity:{connection_id:'connection',provider:'99food',name:'Marca A',logo_revision:'revision'}}};
test('automatic and manual logos use separate immutable authorization scopes',async t=>{
 const priorDoc=globalThis.document,priorImage=globalThis.Image;
 globalThis.document={};
 globalThis.Image=class{naturalWidth=10;naturalHeight=10;set src(v){this.onload()}};
 t.after(()=>{if(priorDoc===undefined)delete globalThis.document;else globalThis.document=priorDoc;if(priorImage===undefined)delete globalThis.Image;else globalThis.Image=priorImage});
 const calls=[];
 const client={functions:{invoke:async(name,opts)=>{calls.push(opts.body);return {data:{connectionId:'connection',revision:'revision',mime:'image/png',image:'AAAA'}}}}};
 const job=manualCopyJob(order,'store','123','Main');
 assert.equal((await loadMarketplaceOrderReceiptLogo(client,job)).revision,'revision');
 assert.deepEqual(calls[0],{action:'read-order',store_id:'store',order_id:'order',connection_id:'connection',revision:'revision'});
 assert.equal((await loadMarketplaceReceiptLogo(client,{...job,id:'print-job'})).revision,'revision');
 assert.deepEqual(calls[1],{action:'read',store_id:'store',job_id:'print-job',connection_id:'connection',revision:'revision'});
 assert.equal(await loadMarketplaceOrderReceiptLogo(client,{...job,receipt:{...job.receipt,marketplace_connection_id:'another'}}),null);
 assert.equal(calls.length,2);
 assert.equal(await loadMarketplaceOrderReceiptLogo({functions:{invoke:async()=>({data:{connectionId:'other',revision:'revision',mime:'image/png',image:'AAAA'}})}},job),null);
});
test('manual copy prepares order-bound artwork, sends once, and never claims or enqueues Windows jobs',async()=>{
 const actions=[];
 const client={rpc:async(name,args)=>{actions.push(name);assert.equal(name,'is_store_manager');return {data:true}},from:name=>{assert.equal(name,'orders');return {select:()=>({eq:()=>({eq:()=>({maybeSingle:async()=>({data:order})})})})}}};
 const result=await sendManualCopy({client,storeId:'store',storeName:'Main',orderId:'order',displayNumber:'123',requestId:'req',isActive:()=>true,
  call:async(cmd,args)=>{actions.push(cmd);return cmd==='routes'?{balcao:{address:'paired',width:58}}:'submitted'},
  render:(job,width,opts)=>{assert.equal(width,58);assert.equal(job.store_id,'store');assert.equal(opts.marketplaceLogo.revision,'revision');return 'artwork'},
  prepareOptions:async job=>{assert.equal(job.order_id,'order');assert.equal(job.receipt.marketplace_identity.name,'Marca A');return {marketplaceLogo:{connectionId:'connection',revision:'revision'}}}
 });
 assert.equal(result,'submitted');assert.deepEqual(actions,['is_store_manager','routes','manualCopy']);
});
