import {test} from 'node:test';
import assert from 'node:assert/strict';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {dispatchMerchantLalamoveSandbox,dispatchMerchantLalamoveSandboxWithLedger,lalamoveSyntheticContactFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant-dispatch.mjs';
const time=1775000000000,id=n=>'bc100000-0000-0000-0000-'+String(n).padStart(12,'0');
const fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const c={environment:'sandbox',environmentVerified:true,syntheticFixtureVerified:true,bindingVerified:true,reservationId:id(1),storeId:id(2),orderId:id(3),estimateId:'12345',serviceType:'MOTORCYCLE',stopIds:['stop-a','stop-b'],credentialRevision:1,feeCents:900,createdAt:time-10000,expiresAt:time+100000,vehicle:'moto',routeMeters:2500,sender:{name:'Synthetic sender',phone:'+5500000000000'},recipient:{name:'Synthetic recipient',phone:'+5500000000000'},fields,accountFingerprint:await lalamoveAccountFingerprint(fields.api_key,'sandbox')};
function fixture({changed=false,lost=false,wrongPermit=false,changedResponse=false}={}){
 const calls=[],saved=[];
 const opts={now:()=>time,begin:async (reservation,contactFingerprint)=>{calls.push('begin');assert.equal(reservation,c.reservationId);assert.equal(contactFingerprint,await lalamoveSyntheticContactFingerprint(c));return {...c,permitId:id(9),contactFingerprint,provider:'lalamove',accountReference:c.accountFingerprint,state:'sending',feeCents:wrongPermit?100:c.feeCents}},finish:async r=>{calls.push('finish');saved.push(r);return {state:r.state}},fetcher:async(url,o)=>{
  assert.match(o.headers.Authorization,/^hmac pk_test_fixture:/);
  if(o.method==='GET'){calls.push('quote');assert.equal(url,'https://rest.sandbox.lalamove.com/v3/quotations/12345');return Response.json({data:{quotationId:c.estimateId,serviceType:c.serviceType,priceBreakdown:{currency:'BRL',total:changed?'10.00':'9.00'},stops:c.stopIds.map(stopId=>({stopId})),expiresAt:new Date(c.expiresAt).toISOString()}})}
  calls.push('send');assert.equal(url,'https://rest.sandbox.lalamove.com/v3/orders');assert.equal(o.method,'POST');const b=JSON.parse(o.body).data;assert.equal(b.quotationId,c.estimateId);assert.equal(b.sender.stopId,c.stopIds[0]);assert.equal(b.recipients[0].stopId,c.stopIds[1]);assert.equal(b.metadata.pitaccoReservation,c.reservationId);
  if(lost)throw Error('timeout');return Response.json({data:{orderId:'98765',quotationId:c.estimateId,priceBreakdown:{currency:'BRL',total:changedResponse?'10.00':'9.00'}}});
 }};
 return {calls,saved,opts};
}
test('checks exact price before consuming one send permit and persists confirmed reference',async()=>{
 const f=fixture();assert.deepEqual(await dispatchMerchantLalamoveSandbox(c,f.opts),{state:'submitted'});assert.deepEqual(f.calls,['quote','begin','send','finish']);assert.deepEqual(f.saved,[{reservationId:c.reservationId,permitId:id(9),providerReference:'98765',state:'submitted'}]);
});
test('price changes, expired offers, live credentials and invalid permits never send',async()=>{
 const f=fixture({changed:true});await assert.rejects(dispatchMerchantLalamoveSandbox(c,f.opts),/quote_changed/);assert.deepEqual(f.calls,['quote']);
 const g=fixture({wrongPermit:true});await assert.rejects(dispatchMerchantLalamoveSandbox(c,g.opts),/reservation_mismatch/);assert.deepEqual(g.calls,['quote','begin']);
 for(const input of [{...c,environment:'production'},{...c,expiresAt:time},{...c,syntheticFixtureVerified:false}]){const h=fixture();await assert.rejects(dispatchMerchantLalamoveSandbox(input,h.opts),/unverified_context/);assert.equal(h.calls.length,0)}
});
test('lost reply or unexpected charged price locks result without a second request',async()=>{
 for(const cfg of [{lost:true},{changedResponse:true}]){const f=fixture(cfg);assert.deepEqual(await dispatchMerchantLalamoveSandbox(c,f.opts),{state:'uncertain'});assert.equal(f.calls.filter(s=>s==='send').length,1);assert.equal(f.saved[0].providerReference,cfg.lost?null:'98765')}
});

test('ledger bridge uses the exact permit RPC and acknowledges only the matching result',async()=>{
 const f=fixture(),requests=[];
 const rpc=async(name,p)=>{
  requests.push({name,p});
  if(name==='pitacco_delivery_hub_sandbox_begin')return f.opts.begin(p.p_reservation,p.p_contact_fingerprint);
  if(name==='pitacco_delivery_hub_sandbox_finish')return f.opts.finish({reservationId:p.p_reservation,permitId:p.p_permit,providerReference:p.p_reference,state:p.p_state});
  throw Error('unexpected RPC');
 };
 assert.deepEqual(await dispatchMerchantLalamoveSandboxWithLedger(c,{rpc,fetcher:f.opts.fetcher,now:f.opts.now}),{state:'submitted'});
 assert.deepEqual(requests,[{name:'pitacco_delivery_hub_sandbox_begin',p:{p_reservation:c.reservationId,p_contact_fingerprint:await lalamoveSyntheticContactFingerprint(c)}},{name:'pitacco_delivery_hub_sandbox_finish',p:{p_reservation:c.reservationId,p_permit:id(9),p_reference:'98765',p_state:'submitted'}}]);
});
