
import test from 'node:test';
import assert from 'node:assert/strict';
import {reservePixSession,loadPixSession,clearCompletedPixSession,clearUnpaidPixSession,requestCommercialPix,pixViewState} from '../marketing/assets/commercial-pix-checkout.mjs';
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

test('storefront routes Mercado Pago separately from normal order RPC and restores its session',async()=>{
 const {readFileSync}=await import('node:fs');
 const html=readFileSync(new URL('../marketing/cardapio.html',import.meta.url),'utf8');
 const start=html.indexOf("$('checkout').onsubmit=async event=>{");
 const end=html.indexOf('// V2 checkout:',start);
 const submit=html.slice(start,end);
 assert.ok(submit.indexOf("if(pendingRequest?.p_payment==='pix_mercado_pago'){await openCommercialPix();return;}")>0);
 assert.ok(submit.indexOf('await openCommercialPix()')<submit.indexOf("let endpoint="));
 assert.match(html,/else \{restoreCartDraft\(\);await restoreCommercialPixSession\(\);\}/);
 assert.match(html,/if\(commercialPixSession\)\{await openCommercialPix\(\);return;\}/);
 assert.match(html,/commercialPixSession=m.reservePixSession\(slug,pendingRequest.p_request\);\s*commercialPixResult=null;/);
});

test('only server-confirmed unpaid terminal checkout may release its browser session',()=>{
 const s=storage(),session=reservePixSession(slug,id,{storage:s,random:{getRandomValues:a=>a.fill(7)}});
 const rejected={checkout_id:id,restart_allowed:true,dispatch_state:'recorded',finalization_state:'waiting',payment_status:'rejected'};
 for(const patch of [{restart_allowed:false},{payment_status:'approved'},{payment_status:'pending'},{payment_status:'refunded'},{checkout_id:'wrong'},{dispatch_state:'claimed'},{order:{order_id:id}},{finalization_state:'review_required'}]){
  assert.equal(clearUnpaidPixSession(session,{...rejected,...patch},s),false);assert.deepEqual(loadPixSession(slug,s),session);
 }
 assert.equal(clearUnpaidPixSession(session,rejected,s),true);assert.equal(loadPixSession(slug,s),null);
});

test('expired undispatched reservation can restart only after explicit server fence',()=>{
 const st=storage(),session=reservePixSession(slug,id,{storage:st,random:{getRandomValues:a=>a.fill(8)}});
 const result={checkout_id:id,dispatch_state:'reserved',payment_status:null,finalization_state:'waiting',restart_allowed:false};
 assert.equal(clearUnpaidPixSession(session,result,st),false);
 assert.equal(clearUnpaidPixSession(session,{...result,restart_allowed:true,dispatch_state:'claimed'},st),false);
 assert.equal(clearUnpaidPixSession(session,{...result,restart_allowed:true},st),true);
 assert.equal(pixViewState({...result,restart_allowed:true}).poll,false);
});
