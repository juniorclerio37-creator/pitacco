import test from 'node:test';
import assert from 'node:assert/strict';
import {businessDay,isDailyOrder} from '../dailyOrders.mjs';
test('Brasilia midnight keeps prior open orders and archives prior terminal orders',()=>{
 const now='2026-11-26T03:00:00Z',day=businessDay(now),old={created_at:'2026-11-26T02:59:59Z'},today={created_at:now};
 assert.equal(day,'2026-11-26');assert.equal(businessDay(old.created_at),'2026-11-25');
 for(const stage of ['analysis','preparing','ready','delivery','scheduled'])assert.equal(isDailyOrder(old,stage,day),true);
 for(const stage of ['completed','cancelled','rejected']){assert.equal(isDailyOrder(old,stage,day),false);assert.equal(isDailyOrder(today,stage,day),true);}
});

test('historical 99Food reconciliation is excluded only from the daily operational board',()=>{
 const day='2026-12-14';
 const recovered={source:'99food',status:'accepted',preparation_status:'completed',created_at:'2026-12-14T12:00:00Z',
  receipt:{source:'99food',environment:'production',provider_status:600,provider_historical_recovery:true,is_test:false,test:false,provider_sandbox:false}};
 for(const stage of ['analysis','preparing','ready','delivery','scheduled','completed','cancelled','historical'])
  assert.equal(isDailyOrder(recovered,stage,day),false);
 for(const number of ['542014','542012','542003']){
  assert.equal(isDailyOrder({...recovered,receipt:{...recovered.receipt,display_number:number}},'completed',day),false);
 }
 assert.equal(isDailyOrder({...recovered,receipt:{...recovered.receipt,provider_historical_recovery:false}},'completed',day),true);
 assert.equal(isDailyOrder({...recovered,source:'ifood'},'completed',day),true);
 assert.equal(isDailyOrder({...recovered,preparation_status:'ready'},'ready',day),true);
 assert.equal(isDailyOrder({...recovered,receipt:{...recovered.receipt,provider_status:500}},'delivery',day),true);
 assert.equal(isDailyOrder({...recovered,receipt:{...recovered.receipt,provider_historical_recovery:'true'}},'completed',day),true);
 assert.equal(isDailyOrder({...recovered,receipt:{...recovered.receipt,environment:'sandbox'}},'completed',day),true);
});
