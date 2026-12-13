import test from 'node:test';
import assert from 'node:assert/strict';
import {relay} from '../cloudflare/99food-production-relay.mjs';
const url='https://pitacco.com.br/api/integrations/webhooks/99food/production';
const signature='a'.repeat(32);
const raw='{"order_id":5764709462220803681,"message":"ação"}';
const request=(body=raw,sign=signature)=>new Request(url,{method:'POST',headers:{'didi-header-sign':sign,'content-type':'application/json'},body});
test('preserves exact signed bytes and only trusts confirmed ACK',async()=>{
 let count=0;
 const result=await relay(request(),async(target,opt)=>{
  count++;assert.equal(target,'https://api.pitacco.com.br/99food/production');
  assert.equal(opt.headers['didi-header-sign'],signature);
  assert.equal(new TextDecoder().decode(opt.body),raw);
  assert.equal(opt.redirect,'manual');
  return Response.json({errno:0,errmsg:'ok'});
 });
 assert.equal(count,1);assert.equal(result.status,200);assert.deepEqual(await result.json(),{errno:0,errmsg:'ok'});
});
test('disabled or unavailable receiver never produces an ACK',async()=>{
 for(const [status,body] of [[503,{errno:1,errmsg:'disabled'}],[403,{errno:1,errmsg:'forbidden'}],[200,{errno:0,errmsg:'other'}],[302,{errno:0,errmsg:'ok'}]]){
  const result=await relay(request(),async()=>Response.json(body,{status}));
  assert.notEqual(result.status,200);assert.equal((await result.json()).errno,1);
 }
 const result=await relay(request(),async()=>{throw Error('offline')});
 assert.equal(result.status,503);
});
test('rejects malformed signature, wrong path, GET and excessive payload',async()=>{
 const never=async()=>{assert.fail('unexpected relay')};
 assert.equal((await relay(request(raw,'bad'),never)).status,403);
 assert.equal((await relay(new Request(url),never)).status,405);
 assert.equal((await relay(new Request(url+'/other'),never)).status,404);
 assert.equal((await relay(request('x'.repeat(1048577)),never)).status,413);
});
