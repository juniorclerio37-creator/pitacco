
import test from 'node:test';
import assert from 'node:assert/strict';
import {reservePixSession,loadPixSession,clearCompletedPixSession,requestCommercialPix,pixViewState} from '../marketing/assets/commercial-pix-checkout.mjs';
const id='00000000-0000-4000-8000-000000000001',slug='fixture-store';
const storage=()=>{const data=new Map();return {getItem:k=>data.get(k)||null,setItem:(k,v)=>data.set(k,v),removeItem:k=>data.delete(k)}};
test('browser preserves one checkout capability and never stores payer data',()=>{
 const s=storage(),r={getRandomValues:a=>a.fill(7)},session=reservePixSession(slug,id,{storage:s,random:r});
 assert.equal(session.capability,'07'.repeat(32));assert.deepEqual(loadPixSession(slug,s),session);
 assert.deepEqual(reservePixSession(slug,id,{storage:s,random:r}),session);
 assert.throws(()=>reservePixSession(slug,'00000000-0000-4000-8000-000000000002',{storage:s,random:r}));
 assert.equal(clearCompletedPixSession(session,{checkout_id:id,payment_status:'approved',finalization_state:'waiting'},s),false);
 assert.equal(clearCompletedPixSession(session,{checkout_id:id,payment_status:'approved',finalization_state:'completed',order:{order_id:id,payment_status:'paid'}},s),true);
 assert.equal(loadPixSession(slug,s),null);
});
test('browser queries same capability without payer data and never renders expired QR or early order success',async()=>{
 const session={slug,checkoutId:id,capability:'a'.repeat(64)},now=Date.parse('2026-12-05T20:00:00Z');
 const pending={checkout_id:id,amount_cents:4255,payment_status:'pending',finalization_state:'waiting',qr_code:'fixture-qr-code-1234567890',qr_code_base64:'aGVsbG8gd29ybGQ=',qr_expires_at:'2026-12-05T20:01:00Z'};
 const result=await requestCommercialPix(session,'recover',{fetcher:async(url,o)=>{assert.equal(url,'/api/checkout/mercado-pago');assert.deepEqual(JSON.parse(o.body),{action:'recover',...session});return Response.json(pending)}});
 assert.equal(pixViewState(result,now).payable,true);assert.equal(pixViewState(result,now+60000).payable,false);
 assert.equal(pixViewState({...pending,payment_status:'approved'},now).complete,false);
 assert.equal(pixViewState({...pending,payment_status:'approved',finalization_state:'completed',order:{order_id:id,payment_status:'paid'}},now).complete,true);
});
