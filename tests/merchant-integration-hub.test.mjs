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
