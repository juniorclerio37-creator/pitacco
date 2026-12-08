import test from 'node:test';
import assert from 'node:assert/strict';
import {expireAsaasPayment} from '../supabase/functions/pitacco-asaas-commercial-pix/expire-payment.mjs';
const job={invoice_id:'00000000-0000-0000-0000-000000000001',customer_id:'cus_fixture',payment_id:'pay_fixture',amount_cents:5990,beforeDelete:async()=>true};
const item={id:job.payment_id,customer:job.customer_id,externalReference:'pitacco:invoice:'+job.invoice_id,value:59.9,status:'OVERDUE',deleted:false};
test('expired charge deleted only after identity validation and confirmed by GET',async()=>{
 const calls=[];let deleted=false;
 const result=await expireAsaasPayment({job,request:async(path,method)=>{calls.push(method);if(method==='DELETE'){deleted=true;return {id:item.id,deleted:true}}return {...item,deleted}}});
 assert.deepEqual(calls,['GET','DELETE','GET']);assert.equal(result.state,'deleted');
});
test('settled charges, mismatches, active subscriptions and uncertain reservations never deleted',async()=>{
 for(const payment of [{...item,status:'RECEIVED'},{...item,customer:'cus_other'},{...item,value:10},{...item,subscription:'sub_fixture'}]){
  const calls=[];await expireAsaasPayment({job,request:async(path,method)=>{calls.push(method);return payment}});assert.deepEqual(calls,['GET']);
 }
 assert.equal((await expireAsaasPayment({job:{...job,payment_id:null},request:async()=>({hasMore:false,data:[]})})).state,'review_required');
});
test('a DELETE timeout does not trigger a second DELETE',async()=>{
 const methods=[];const result=await expireAsaasPayment({job,request:async(path,method)=>{methods.push(method);if(method==='DELETE')throw Error('timeout');return item}});
 assert.equal(result.state,'uncertain');
 const next=await expireAsaasPayment({job:{...job,delete_attempted:true},request:async(path,method)=>{methods.push(method);return item}});
 assert.equal(next.state,'review_required');assert.deepEqual(methods,['GET','DELETE','GET']);
});
test('expired charge without persisted deletion authorization stays payable for reconciliation',async()=>{
 const methods=[];const result=await expireAsaasPayment({job:{...job,beforeDelete:async()=>false},request:async(path,method)=>{methods.push(method);return item}});
 assert.equal(result.state,'review_required');assert.deepEqual(methods,['GET']);
});
test('provider-confirmed late payment stays in settlement path',async()=>{
 let n=0;const result=await expireAsaasPayment({job,request:async(path,method)=>{if(method==='DELETE')return {id:item.id,deleted:true};return ++n===1?item:{...item,status:'CONFIRMED',deleted:true}}});
 assert.equal(result.state,'paid');
});
