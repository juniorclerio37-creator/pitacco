import {test} from 'node:test';import assert from 'node:assert/strict';
import {readStaffKitchen,markStaffKitchenReady} from '../revisions/0.12/web/staffKitchenClient.mjs';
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
