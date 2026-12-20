import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../revisions/0.12/'+p,import.meta.url),'utf8');
test('merchant hub replaces static unavailable marketplace cards and retains iFood flow',()=>{
 const overlay=read('ifood_merchant_orders.py'),ui=read('web/MerchantIntegrationHub.jsx');
 assert.ok(overlay.includes('<MerchantIntegrationHub key={selected} client={supabase} storeId={selected} storeName={active.name} manager={manager}/>'));
 assert.ok(ui.includes('<IfoodConnections key={storeId} client={client} storeId={storeId} canRead={manager}/>'));
 assert.ok(ui.includes("client.rpc('pitacco_ifood_connections',{p_store:storeId})"));
 assert.ok(ui.includes("client.rpc('pitacco_merchant_integration_catalog',{p_store:storeId})"));
 assert.ok(ui.includes("catalog.error?[]:merchantIntegrationCatalog(catalog.data)"));
});
test('merchant catalog refresh is manager-only, scoped and rejects stale store results',()=>{
 const ui=read('web/MerchantIntegrationHub.jsx');
 assert.ok(ui.includes('if(!manager||!live||running)return'));
 assert.ok(ui.includes('if(!live||seq!==generation.current)return'));
 assert.ok(ui.includes('live=false;generation.current++'));
 assert.ok(ui.includes("document.visibilityState==='visible'"));
 assert.ok(ui.includes('},[client,storeId,manager])'));
 assert.ok(!ui.includes('localStorage'));
 assert.ok(!ui.includes('service_role'));
});

test('merchant partner configuration and recovery preferences open in modal dialogs',()=>{
 const ui=read('web/MerchantIntegrationHub.jsx'),css=read('web/merchant-integration-hub.css');
 assert.ok(ui.includes('el.showModal()'));
 assert.ok(ui.includes('aria-haspopup="dialog"'));
 assert.ok(ui.includes('<dialog ref={detail}'));
 assert.ok(ui.includes('onCancel={e=>{e.preventDefault();closeDialog()}}'));
 assert.ok(ui.includes('recoveryOpen?<MerchantDeliveryRecoverySettings'));
 assert.ok(!ui.includes('scrollIntoView'));
 assert.ok(css.includes('.mih-config-dialog>.mih-config-body'));
 assert.ok(css.includes('100dvh'));
 const modern=read('web/MerchantModern.jsx');
 assert.ok(modern.includes('export function ModernModal'));
 assert.ok(modern.includes('el.showModal()'));
});


import {ifoodConnectionCapacity} from '../revisions/0.12/web/integrationAvailability.mjs';
test('iFood counts linked and pending identities once, excludes tests and rejects fourth account',()=>{
 const ids=Array.from({length:5},(_,i)=>'00000000-0000-4000-8000-00000000000'+(i+1));
 const rows=[{merchant_id:ids[0],enabled:true,test_only:false},{merchant_id:ids[1],enabled:false,test_only:false},{merchant_id:ids[4],enabled:true,test_only:true}];
 const requests=[{merchant_id:ids[1],state:'awaiting'},{merchant_id:ids[2],state:'pending'},{merchant_id:ids[3],state:'rejected'}];
 const c=ifoodConnectionCapacity(rows,requests);
 assert.equal(c.linked,2);assert.equal(c.pending,1);assert.equal(c.available,0);
 assert.equal(c.canRequest(ids[3]),false);assert.equal(c.canRequest(ids[0]),false);
 assert.equal(c.canRequest(ids[1]),true);assert.equal(c.canRequest(ids[2]),true);
 const free=ifoodConnectionCapacity(rows,[]);
 assert.equal(free.available,1);assert.equal(free.canRequest(ids[3]),true);
 assert.equal(ifoodConnectionCapacity([...rows,rows[0]],[]),null);
 assert.equal(ifoodConnectionCapacity([{merchant_id:ids[0],enabled:true}],[]),null);
 assert.equal(ifoodConnectionCapacity(rows,[{merchant_id:ids[0],state:'unknown'}]),null);
 assert.equal(ifoodConnectionCapacity(null,[]),null);
});
test('iFood management shows capacity only from verified data and guards submission',()=>{
 const ui=read('web/IfoodConnections.jsx');
 assert.ok(ui.includes('ifoodConnectionCapacity(rows,requests)'));
 assert.ok(ui.includes('!capacity?.canRequest(merchant.trim())'));
 assert.ok(ui.includes('!capacity.canRequest(merchant.trim())'));
 assert.ok(ui.includes('setReady(false);setError('));
 assert.ok(ui.includes('capacity.linked} de 3 contas vinculadas'));
});

import {merchant99FoodSummary,merchantHubProviderVisible} from '../revisions/0.12/web/integrationAvailability.mjs';
test('99Food status reflects verified production scope; pending secondary cannot mask active primary',()=>{
 const store='store-1',a={id:'a',provider:'99food',store_id:store,slot:1,state:'authorized'},b={id:'b',provider:'99food',store_id:store,slot:2,state:'pending'};
 assert.deepEqual(merchant99FoodSummary([a,b],[{id:'a',verified:true,scope_enabled:true},{id:'b',review_state:'awaiting'}],store),{state:'active',active:1,total:2});
 assert.equal(merchant99FoodSummary([a],[{id:'a',verified:true,scope_enabled:false}],store).state,'paused');
 assert.equal(merchant99FoodSummary([a],[],store).state,'attention');
 assert.equal(merchant99FoodSummary([b],[{id:'b',review_state:'awaiting'}],store).state,'pending');
 assert.equal(merchant99FoodSummary([b],[{id:'b',review_state:'rejected'}],store).state,'attention');
 assert.equal(merchant99FoodSummary([],[],store).state,'empty');
 assert.equal(merchant99FoodSummary([{...a,store_id:'foreign'}],[],store),null);
 assert.equal(merchant99FoodSummary([a],[{id:'foreign',verified:true,scope_enabled:true}],store),null);
 assert.equal(merchant99FoodSummary([a,a],[],store),null);
 assert.equal(merchant99FoodSummary(null,[],store),null);
 assert.equal(merchantHubProviderVisible('keeta'),false);
 assert.equal(merchantHubProviderVisible('99food'),true);
 const ui=read('web/MerchantIntegrationHub.jsx');
 assert.ok(ui.includes("pitacco_marketplace_accounts_v2"));
 assert.ok(ui.includes("pitacco_merchant_99food_review_v2"));
 assert.ok(!ui.includes("['99food','keeta']"));
 assert.ok(ui.includes("published.filter(merchantHubProviderVisible)"));
 assert.ok(read('web/integrationCatalog.mjs').includes("id:'keeta'"),'Control Center retains Keeta');
});
