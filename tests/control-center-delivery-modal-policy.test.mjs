import {test} from 'node:test';
import assert from 'node:assert/strict';
import {eligiblePartnerVehicles,partnerQuoteVehicleAllowed,planPartnerModalQuotes} from '../supabase/functions/_shared/integration-delivery-modal-policy.mjs';
import {compareDeliveryQuotes} from '../supabase/functions/_shared/integration-delivery-quote-comparison.mjs';
const now=1775000000000,base={environment:'production',externalOrderId:'fixture',provider:'lalamove',currency:'BRL',feeCents:900,createdAt:now-1000,expiresAt:now+60000,durationMinutes:15,distanceMeters:2500,vehicleVerified:true};
const bike={...base,estimateId:'bike_quote',vehicle:'bike',feeCents:700},moto={...base,estimateId:'moto_quote',vehicle:'moto'};
const options={environment:'production',externalOrderId:'fixture',now};
test('Exact 3 km and 7 km boundaries use integer route meters',()=>{
 for(const d of [null,undefined,NaN,-1,0,2.5,7001])assert.deepEqual(eligiblePartnerVehicles(d),[]);
 for(const d of [1,2999,3000])assert.deepEqual(eligiblePartnerVehicles(d),['bike','moto']);
 for(const d of [3001,6999,7000])assert.deepEqual(eligiblePartnerVehicles(d),['moto']);
});
test('Only authorized verified partner services are planned',()=>{
 const a={provider:'lalamove',authorized:true,serviceVerified:true,vehicle:'bike',serviceType:'fixture_bike'};
 const b={...a,vehicle:'moto',serviceType:'fixture_moto'};
 const services=[a,b,a,{...b,provider:'99entrega',serviceVerified:false},{...a,provider:'uber-direct',authorized:false},{...b,vehicle:'car'},{...a,provider:'own'}];
 assert.deepEqual(planPartnerModalQuotes(3000,services).map(x=>x.vehicle),['bike','moto']);
 assert.deepEqual(planPartnerModalQuotes(3001,services).map(x=>x.vehicle),['moto']);
 assert.deepEqual(planPartnerModalQuotes(7001,services),[]);
});
test('Both modals of the same provider survive comparison; longer distance and unknown modals are excluded',()=>{
 assert.deepEqual(compareDeliveryQuotes([bike,moto],{...options,routeMeters:3000}).map(x=>x.estimateId),['bike_quote','moto_quote']);
 assert.deepEqual(compareDeliveryQuotes([bike,moto],{...options,routeMeters:3001}).map(x=>x.estimateId),['moto_quote']);
 assert.deepEqual(compareDeliveryQuotes([bike,moto],options),[]);
 assert.deepEqual(compareDeliveryQuotes([bike,moto],{...options,routeMeters:7001}),[]);
 assert.equal(partnerQuoteVehicleAllowed({...bike,distanceMeters:3001},2500),false);
 assert.equal(partnerQuoteVehicleAllowed({...moto,distanceMeters:7001},2500),false);
 assert.equal(partnerQuoteVehicleAllowed({...moto,vehicleVerified:false},2500),false);
 assert.equal(partnerQuoteVehicleAllowed({...moto,vehicle:null},2500),false);
 assert.equal(partnerQuoteVehicleAllowed({...moto,vehicle:'car'},2500),false);
});
test('Wrong environment, expired offers, and foreign orders never compete',()=>{
 const other={...moto,provider:'99entrega',estimateId:'99_moto'};
 const candidates=[bike,moto,other,{...moto,provider:'ifood-shipping',environment:'sandbox'},{...bike,provider:'uber-direct',expiresAt:now},{...bike,externalOrderId:'other'}];
 assert.deepEqual(compareDeliveryQuotes(candidates,{...options,routeMeters:3000}).map(x=>x.estimateId),['bike_quote','99_moto','moto_quote']);
});

test('Lalamove without a confirmed bicycle service offers only motorcycle, even below 3 km',()=>{
 const motoService={provider:'lalamove',authorized:true,serviceVerified:true,vehicle:'moto',serviceType:'fixture_moto'};
 const unverifiedBike={...motoService,vehicle:'bike',serviceType:'fixture_bike',serviceVerified:false};
 assert.deepEqual(planPartnerModalQuotes(1800,[motoService,unverifiedBike]).map(x=>x.vehicle),['moto']);
 assert.deepEqual(planPartnerModalQuotes(1800,[motoService]).map(x=>x.vehicle),['moto']);
 assert.deepEqual(planPartnerModalQuotes(3000,[{...unverifiedBike,serviceVerified:true},motoService]).map(x=>x.vehicle),['bike','moto']);
 assert.deepEqual(planPartnerModalQuotes(3001,[{...unverifiedBike,serviceVerified:true},motoService]).map(x=>x.vehicle),['moto']);
});

test('only Lalamove distinguishes bicycle range; other partners have their own service policy',()=>{
 assert.equal(partnerQuoteVehicleAllowed({...bike,provider:'ifood-shipping',distanceMeters:7000},null,'partner'),true);
 assert.equal(partnerQuoteVehicleAllowed({...bike,provider:'ifood-shipping',distanceMeters:7001},null,'partner'),false);
 for(const provider of ['uber-direct','99entrega']){
  assert.equal(partnerQuoteVehicleAllowed({...bike,provider},2500),false);
  assert.equal(partnerQuoteVehicleAllowed({...moto,provider},2500),true);
 }
 assert.equal(partnerQuoteVehicleAllowed({...bike,provider:'ifood-shipping',vehicleVerified:false},2500),false);
});

test('provider-assigned iFood estimates only qualify for verified sandbox comparison',()=>{
 const q={...moto,provider:'ifood-shipping',environment:'sandbox',vehicle:'provider_assigned',vehicleVerified:false,serviceVerified:true,distanceMeters:7000};
 assert.equal(partnerQuoteVehicleAllowed(q,null,'partner'),true);
 for(const changes of [{environment:'production'},{provider:'uber-direct'},{serviceVerified:false},{vehicleVerified:true},{distanceMeters:7001},{distanceMeters:null}])assert.equal(partnerQuoteVehicleAllowed({...q,...changes},null,'partner'),false);
 assert.equal(partnerQuoteVehicleAllowed(q,2500),false);
});
