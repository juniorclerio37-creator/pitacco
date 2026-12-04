import {test} from 'node:test';
import assert from 'node:assert/strict';
import {read99EntregaTestCard,readUberDirectTestCard,readLalamoveTestCard} from '../supabase/functions/_shared/integration-partner-card-readers.mjs';
const base={environment:'sandbox',environmentVerified:true,testFixture:true,bindingVerified:true,providerOrderId:'order1',externalOrderId:'external1',accessToken:'test-token'};
test('99Entrega waiting displays current courier, cancellation and replacement hide identity',async()=>{
 const d={external_order_id:'external1',order_id:'order1',new_order_id:'',status:'waiting',vehicle_type:'entrega_moto',driver_info:{name:'Fixture Driver',phone:'secret-phone',vehicle_info:{plate_no:'ABC1D23'}}};
 const read=data=>read99EntregaTestCard(base,{fetcher:async()=>Response.json({errno:0,data})});
 const a=await read(d);assert.equal(a.state,'courier_on_way');assert.equal(a.driver.name,'Fixture Driver');assert.equal(a.vehicle,'moto');assert.equal(a.driver.phone,undefined);
 const b=await read({...d,new_order_id:'order2'});assert.equal(b.state,'reassigning');assert.equal(b.driver,undefined);
 assert.equal((await read({...d,status:'canceled'})).state,'attention');
});
test('Uber pickup imminent does not imply arrival, rejects live mode and unexpected ID',async()=>{
 const c={...base,providerOrderId:'del_fixture',customerId:'f1000000-0000-0000-0000-000000000001'};
 const data={id:c.providerOrderId,live_mode:false,status:'pickup',courier_imminent:true,batch_id:'bat_fixture',courier:{name:'Fixture',vehicle_type:'motorcycle',vehicle_license_plate:'**1234'}};
 const read=d=>readUberDirectTestCard(c,{fetcher:async()=>Response.json(d)});
 assert.equal((await read(data)).state,'courier_on_way');assert.equal((await read(data)).driver.plate,'**1234');
 await assert.rejects(read({...data,live_mode:true}),/invalid_response/);
 await assert.rejects(read({...data,id:'del_other'}),/invalid_response/);
});
test('Lalamove protects string IDs and rejects changed assignments between queries',async()=>{
 const c={...base,providerOrderId:'1234567890123456789',apiKey:'pk_test_fixture',apiSecret:'sk_test_fixture'};
 let calls=0;const order={orderId:c.providerOrderId,driverId:'123',status:'ON_GOING'};
 const result=await readLalamoveTestCard(c,{fetcher:async(url,opts)=>{
  calls++;assert.equal(opts.method,'GET');assert.match(url,/rest\.sandbox\.lalamove\.com/);
  return Response.json({data:calls===2?{driverId:'123',name:'Fixture',plateNumber:'ABC'}:calls===3?{...order,driverId:'456'}:order});
 }});
 assert.equal(calls,3);assert.equal(result.state,'checking');assert.equal(result.driver,undefined);
});
test('unverified or production context cannot invoke a provider',async()=>{
 let calls=0;for(const fn of [read99EntregaTestCard,readUberDirectTestCard,readLalamoveTestCard])await assert.rejects(fn({...base,environment:'production'},{fetcher:async()=>{calls++}}),/unverified_context/);assert.equal(calls,0);
});

test('only exact cancellation is observed; return, rejection and expiration are not closure evidence',async()=>{
 const u={...base,providerOrderId:'del_fixture',customerId:'f1000000-0000-0000-0000-000000000001'};
 const ur=status=>readUberDirectTestCard(u,{fetcher:async()=>Response.json({id:u.providerOrderId,live_mode:false,status})});
 assert.equal((await ur('canceled')).cancellationObserved,true);assert.equal((await ur('returned')).cancellationObserved,false);
 const l={...base,providerOrderId:'123',apiKey:'pk_test_fixture',apiSecret:'sk_test_fixture'};
 const lr=status=>readLalamoveTestCard(l,{fetcher:async()=>Response.json({data:{orderId:'123',status}})});
 assert.equal((await lr('CANCELED')).cancellationObserved,true);
 for(const state of ['REJECTED','EXPIRED','ASSIGNING_DRIVER'])assert.equal((await lr(state)).cancellationObserved,false);
});

test('Uber return trip must be verified separately and never implies customer delivery',async()=>{
 const c={...base,providerOrderId:'del_fixture',customerId:'f1000000-0000-0000-0000-000000000001'};
 for(const [original,status,reverse,expected] of [['canceled','dropoff','del_fixture','return_in_progress'],['returned','delivered','del_fixture','return_reported'],['returned','delivered','del_other','return_checking'],['returned','dropoff','del_fixture','return_checking']]){
  let calls=0;
  const result=await readUberDirectTestCard(c,{fetcher:async(url,opts)=>{
   calls++;assert.equal(opts.method,'GET');
   return Response.json(calls===1?{id:c.providerOrderId,live_mode:false,status:original,related_deliveries:[{id:'ret_fixture',relationship:'returned'}]}:{id:'ret_fixture',live_mode:false,status,related_deliveries:[{id:reverse,relationship:'original'}]});
  }});
  assert.equal(calls,2);assert.equal(result.state,'attention');assert.equal(result.occurrence,expected);assert.equal(result.cancellationObserved,false);
 }
});
test('other partner terminal status alone is never a confirmed return',async()=>{
 const n=await read99EntregaTestCard(base,{fetcher:async()=>Response.json({errno:0,data:{external_order_id:'external1',order_id:'order1',new_order_id:'',status:'closed'}})});
 const l=await readLalamoveTestCard({...base,providerOrderId:'123',apiKey:'pk_test_fixture',apiSecret:'sk_test_fixture'},{fetcher:async()=>Response.json({data:{orderId:'123',status:'REJECTED'}})});
 assert.equal(n.occurrence,'delivery_issue');assert.equal(l.occurrence,'delivery_issue');
});
