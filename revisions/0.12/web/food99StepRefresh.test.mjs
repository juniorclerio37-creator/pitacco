import test from 'node:test';
import assert from 'node:assert/strict';
import {confirmedStep,mergeConfirmedStep,preserveNewerStep,watchConfirmedStep} from './food99StepRefresh.mjs';
const scope={id:'order',storeId:'store'};
const order=(provider_status,status,preparation_status,extra={})=>({
 id:scope.id,store_id:scope.storeId,request_id:'request',source:'99food',status,preparation_status,
 receipt:{provider_sandbox:true,is_test:true,test:true,environment:'sandbox',logistics:'loja',provider_status},...extra
});
const pending=order(100,'pending','preparing'),accepted=order(200,'accepted','preparing'),ready=order(400,'accepted','ready');
test('only official exact sandbox states confirm merchant actions',()=>{
 assert.equal(confirmedStep(pending,scope,'confirm'),false);
 assert.equal(confirmedStep(accepted,scope,'confirm'),true);
 assert.equal(confirmedStep(ready,scope,'ready'),true);
 assert.equal(confirmedStep({...accepted,store_id:'other'},scope,'confirm'),false);
 assert.equal(confirmedStep({...accepted,receipt:{...accepted.receipt,is_test:false}},scope,'confirm'),false);
 assert.equal(confirmedStep({...ready,status:'cancelled'},scope,'ready'),false);
});
test('exact authoritative snapshot advances only the corresponding card',()=>{
 const other={...pending,id:'other'};
 assert.deepEqual(mergeConfirmedStep([pending,other],accepted,scope,'confirm'),[accepted,other]);
 assert.deepEqual(mergeConfirmedStep([ready],accepted,scope,'confirm'),[ready]);
 assert.deepEqual(mergeConfirmedStep([{...pending,request_id:'new'}],accepted,scope,'confirm'),[{...pending,request_id:'new'}]);
 const cancelled={...accepted,status:'cancelled'};
 assert.deepEqual(mergeConfirmedStep([cancelled],ready,scope,'ready'),[cancelled]);
});
test('older board read cannot undo later confirmed step, newer read remains authoritative',()=>{
 const map=new Map([[scope.id,{row:ready,scope,action:'ready',at:20}]]);
 assert.deepEqual(preserveNewerStep([pending],map,10),[ready]);
 assert.deepEqual(preserveNewerStep([ready],map,21),[ready]);
 assert.equal(map.size,0);
});
test('bounded watch retries read failures but never mutates provider',async()=>{
 let reads=0,waits=0;
 const got=await watchConfirmedStep({scope,action:'confirm',read:async()=>{
  reads++;if(reads===1)throw Error('network');return reads===2?pending:accepted;
 },wait:async()=>{waits++}});
 assert.equal(got,accepted);assert.equal(reads,3);assert.equal(waits,2);
});
test('switching tenant or cancellation stops watch; pending never becomes success',async()=>{
 let active=true;
 assert.equal(await watchConfirmedStep({scope,action:'confirm',active:()=>active,read:async()=>{active=false;return accepted}}),null);
 assert.equal(await watchConfirmedStep({scope,action:'ready',read:async()=>({...accepted,status:'cancelled'})}),null);
 assert.equal(await watchConfirmedStep({scope,action:'confirm',attempts:2,read:async()=>pending,wait:async()=>{}}),null);
});
