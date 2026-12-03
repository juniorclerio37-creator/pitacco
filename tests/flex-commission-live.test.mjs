import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
test('Flex display requests a server calculation and refreshes on scoped order/delivery events',()=>{
const code=readFileSync(new URL('../revisions/0.12/web/BillingStatus.jsx',import.meta.url),'utf8');
assert.ok(code.includes("rpc('pitacco_commercial_amount_preview',{p_store:storeId,p_day:null})"));
for(const table of ['orders','deliveries'])assert.ok(code.includes("table:'"+table+"',filter:'store_id=eq.'+storeId"));
assert.ok(code.includes('setInterval(request,30000)'));
assert.ok(code.includes('client.removeChannel(channel)'));
assert.ok(code.includes('p.commission_cents==null'));
assert.ok(code.includes('terça-feira às 23h59'));
});
