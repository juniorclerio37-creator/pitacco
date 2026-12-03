import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('one server accrual and gate feed all authorized panels, not local fees or receipts',()=>{
 const code=read('revisions/0.12/web/FlexAccrual.jsx');
 assert.ok(code.includes("'pitacco_owner_flex_live':'pitacco_flex_store_live'"));
 assert.ok(code.includes("['orders','deliveries']"));assert.ok(code.includes("filter:'store_id=eq.'+storeId"));
 assert.ok(code.includes('setInterval(request,30000)'));assert.ok(code.includes('client.removeChannel(channel)'));assert.ok(code.includes('commission_cents==null'));assert.ok(code.includes('terça-feira 23h59'));
 for(const file of ['BillingStatus.jsx','StoreOverview.jsx'])assert.ok(read('revisions/0.12/web/'+file).includes('<FlexCommissionLive'));
 for(const file of ['ControlDashboard.jsx','OwnerCommercialFinance.jsx','OwnerSubscriptions.jsx','ControlWorkspaces.jsx'])assert.ok(read('revisions/0.12/web/'+file).includes('<OwnerFlexAccrual'));
 assert.ok(read('revisions/0.12/merchant_reference_layout.py').includes('client={supabase} manager={manager}'));
});
