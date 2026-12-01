import test from 'node:test';
import assert from 'node:assert/strict';
import {createOperationalReadCache} from '../operationalReadCache.mjs';

test('settings are reused for 30 seconds, then refreshed',async()=>{
 let now=0,calls=0;
 const read=createOperationalReadCache({clock:()=>now});
 const load=async()=>({data:[++calls],error:null});
 assert.deepEqual((await read('acceptance',0,load)).data,[1]);
 now=29999;
 assert.deepEqual((await read('acceptance',0,load)).data,[1]);
 now=30000;
 assert.deepEqual((await read('acceptance',0,load)).data,[2]);
 assert.deepEqual((await read('acceptance',1,load)).data,[3]);
});
test('failed reads never poison cache; scopes and keys are independent',async()=>{
 const a=createOperationalReadCache(),b=createOperationalReadCache();
 assert.equal((await a('sectors',0,async()=>({error:'failure'}))).error,'failure');
 assert.deepEqual((await a('sectors',0,async()=>({data:['a']}))).data,['a']);
 assert.deepEqual((await a('acceptance',0,async()=>({data:['b']}))).data,['b']);
 assert.deepEqual((await b('sectors',0,async()=>({data:['c']}))).data,['c']);
});
