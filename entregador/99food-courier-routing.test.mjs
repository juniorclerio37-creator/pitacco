import test from "node:test";
import assert from "node:assert/strict";
import {invoke99FoodCourier} from "./99food-courier-routing.mjs";
const id="10000000-0000-4000-8000-000000000001";
const production={id,source:"99food",store_id:"8732707e-e0e4-47af-b930-3e7d2d9042b9"};
const sandbox={...production,store_id:"1481c0c6-5b87-4737-9d1a-96ae5c1615d9"};
const body={delivery_id:id,code:"0123"};
function client(){
 const calls=[];
 return {calls,auth:{getSession:async()=>({data:{session:{access_token:"session-token"}}})},
 functions:{invoke:async(...args)=>{calls.push(args);return {data:{status:"confirmed"}}}}};
}
test("production calls only the dedicated route with session",async()=>{
 const sb=client();let calls=0;
 const result=await invoke99FoodCourier(sb,production,body,"public-key",async(url,options)=>{
  calls++;assert.equal(url,"https://api.pitacco.com.br/99food/production/courier");
  assert.equal(options.headers.authorization,"Bearer session-token");
  assert.equal(options.redirect,"error");assert.deepEqual(JSON.parse(options.body),body);
  return {ok:true,json:async()=>({status:"confirmed"})};
 });
 assert.equal(result.data.status,"confirmed");assert.equal(calls,1);assert.equal(sb.calls.length,0);
});
test("transport failure never retries or falls back to sandbox",async()=>{
 const sb=client();let calls=0;
 const result=await invoke99FoodCourier(sb,production,body,"public-key",async()=>{calls++;throw Error("timeout")});
 assert.equal(result.error,true);assert.equal(calls,1);assert.equal(sb.calls.length,0);
});
test("sandbox remains on existing function",async()=>{
 const sb=client();
 await invoke99FoodCourier(sb,sandbox,body,"public-key",()=>{throw Error("wrong route")});
 assert.deepEqual(sb.calls,[["pitacco-99food-courier-code",{body}]]);
});
test("mismatched delivery and non-99Food never send",async()=>{
 const sb=client();let calls=0;
 const fetcher=()=>{calls++;throw Error("unexpected")};
 assert.equal((await invoke99FoodCourier(sb,production,{...body,delivery_id:"other"},"key",fetcher)).error,true);
 assert.equal((await invoke99FoodCourier(sb,{...production,source:"ifood"},body,"key",fetcher)).error,true);
 assert.equal(calls,0);assert.equal(sb.calls.length,0);
});
