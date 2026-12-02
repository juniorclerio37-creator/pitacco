import test from 'node:test';
import assert from 'node:assert/strict';
import {startupRead,retryableStartupRead} from '../merchantStartup.mjs';
test('empty membership is a successful authoritative result, no retry',async()=>{let n=0;assert.deepEqual((await startupRead(async()=>{n++;return {data:[],error:null}},{delay:0})).data,[]);assert.equal(n,1)});
test('temporary gateway failure is retried once',async()=>{let n=0;const result=await startupRead(async()=>++n===1?{status:504,error:{message:'timeout'}}:{data:[{id:'store'}],error:null},{delay:0});assert.equal(n,2);assert.equal(result.data[0].id,'store')});
test('authorization failure does not retry',async()=>{let n=0;await assert.rejects(startupRead(async()=>{n++;return {status:403,error:Error('denied')}},{delay:0}),/denied/);assert.equal(n,1);assert.equal(retryableStartupRead({status:400,error:{code:'42501'}}),false)});
test('slow request receives abort signal and retry budget is bounded',async()=>{let n=0;await assert.rejects(startupRead(signal=>new Promise(resolve=>{n++;signal.addEventListener('abort',()=>resolve({status:0,error:Error('aborted')}),{once:true})}),{timeout:5,delay:0}),/aborted/);assert.equal(n,2)});
