import test from 'node:test';
import assert from 'node:assert/strict';
import {getStoreDeliveryPrint,setStoreDeliveryPrint,readStoreDeliveryPrintForJob} from '../storeDeliveryPrintPreference.mjs';
test('central preference is read by store and writes require confirmation',async()=>{
 const states=new Map();
 const client={rpc:async(name,args)=>{if(name==='pitacco_set_store_delivery_print'){states.set(args.p_store,args.p_enabled);return {data:args.p_enabled}}return {data:states.get(args.p_store)??false}}};
 assert.equal(await getStoreDeliveryPrint(client,'a'),false);
 assert.equal(await setStoreDeliveryPrint(client,'a',true),true);
 assert.equal(await readStoreDeliveryPrintForJob(client,'a'),true);
 assert.equal(await readStoreDeliveryPrintForJob(client,'b'),false);
 assert.equal(await setStoreDeliveryPrint(client,'a',false),false);
 await assert.rejects(setStoreDeliveryPrint(client,'a','true'));
 await assert.rejects(setStoreDeliveryPrint({rpc:async()=>({data:false})},'a',true));
 assert.equal(await readStoreDeliveryPrintForJob({rpc:async()=>({error:Error('offline')})},'a'),false);
});
