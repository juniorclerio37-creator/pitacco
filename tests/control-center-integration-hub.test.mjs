import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {connectorSetupState,integrationAccountModel,integrationCardState} from '../revisions/0.12/web/integrationSetupState.mjs';
import {integrationCatalog,filterIntegrations,integrationStatus} from '../revisions/0.12/web/integrationCatalog.mjs';
test('99Food marketplace and 99Entrega logistics are independent',()=>{
 const food=integrationCatalog.find(p=>p.id==='99food'),delivery=integrationCatalog.find(p=>p.id==='99entrega');
 assert.equal(food.group,'Marketplaces');assert.equal(delivery.group,'Logística');
 assert.notEqual(food.docs,delivery.docs);assert.equal(delivery.target,undefined);
 assert.equal(new Set(integrationCatalog.map(p=>p.id)).size,integrationCatalog.length);
});
test('search and category filters are accent insensitive',()=>{
 assert.ok(filterIntegrations('logistica').some(p=>p.id==='99entrega'));
 assert.deepEqual(filterIntegrations('99','Logística').map(p=>p.id),['99entrega']);
 assert.deepEqual(filterIntegrations('99','Marketplaces').map(p=>p.id),['99food']);
 assert.equal(filterIntegrations('not-a-provider').length,0);
});
test('catalog cannot infer commercial readiness or change credentials',()=>{
 const ifood=integrationCatalog.find(p=>p.id==='ifood');
 assert.equal(integrationStatus(ifood,true),'Vínculos liberados');
 assert.equal(integrationStatus(ifood,false),'Vínculos pausados');
 assert.equal(integrationStatus(ifood,null),'Status não consultado');
 assert.equal(integrationStatus(integrationCatalog.find(p=>p.id==='99entrega'),null),'Conector a implementar');
 const component=readFileSync(new URL('../revisions/0.12/web/ControlIntegrationHub.jsx',import.meta.url),'utf8');
 assert.deepEqual([...component.matchAll(/client\.rpc\('([^']+)'/g)].map(m=>m[1]),['pitacco_ifood_linking_status']);
 assert.ok(component.includes("rpc('pitacco_owner_integration_catalog')"));
 assert.ok(component.includes("rpc('pitacco_partner_vault_status'"));
 const admin=readFileSync(new URL('../revisions/0.12/web/AdminApp.jsx',import.meta.url),'utf8');
 assert.ok(admin.includes("page==='Homologação'&&<ControlIntegrationHub"));
 for(const p of integrationCatalog.filter(p=>p.target))assert.ok(admin.includes('id="'+p.target+'"'));
 for(const c of ['OwnerIfood','Owner99Food','Homologation'])assert.ok(admin.includes('<'+c+' client={client} stores={stores}'));
});

test('Setup cards distinguish sandbox credentials and production approval',()=>{
 const p=integrationCatalog.find(x=>x.id==='uber-direct');
 const row={provider:p.id,connector_ready:false,production_approved:false,platform_enabled:false};
 assert.equal(connectorSetupState(p,null,null).label,'Situação não confirmada');
 assert.equal(connectorSetupState(p,row,{configured:false}).label,'Credenciais de teste pendentes');
 assert.equal(connectorSetupState(p,row,{configured:true}).label,'Credencial de teste cadastrada');
 assert.equal(connectorSetupState(p,{...row,connector_ready:true,production_approved:true},{configured:true}).label,'Pronto para liberar');
 assert.equal(connectorSetupState(p,{...row,connector_ready:true,production_approved:true,platform_enabled:true},null).label,'Liberado para lojistas');
 assert.equal(connectorSetupState(p,{...row,platform_enabled:true},{configured:true}).tone,'warning');
});

test('smart cards distinguish global, linked and merchant-owned accounts without claiming approval',()=>{
 for(const id of ['ifood','ifood-shipping','99food','99entrega'])assert.equal(integrationAccountModel(id).type,'linked');
 assert.equal(integrationAccountModel('99entrega').pending,true);
 for(const id of ['uber-direct','lalamove','pagbank','mercado-pago'])assert.equal(integrationAccountModel(id).type,'merchant');
 for(const id of ['asaas','firebase','sendpulse'])assert.equal(integrationAccountModel(id).type,'central');
 for(const p of integrationCatalog){
  assert.equal(integrationCardState(p,null,null,null).released,false);
  assert.ok(integrationCardState(p,null,null,null).label);
 }
 const p=integrationCatalog.find(x=>x.id==='uber-direct');
 const row={provider:p.id,connector_ready:true,production_approved:false,platform_enabled:true};
 assert.equal(integrationCardState(p,row,null,null).released,false);
 assert.equal(integrationCardState(p,{...row,production_approved:true},null,null).released,true);
 const delivery=integrationCatalog.find(x=>x.id==='99entrega');
 assert.equal(integrationCardState(delivery,null,{configured:false},null).tab,'connect');
});
test('99Food uses actual production configuration instead of generic release flags',()=>{
 const p=integrationCatalog.find(x=>x.id==='99food');
 const legacy={provider:'99food',connector_ready:false,production_approved:false,platform_enabled:false};
 const production={legacy_enabled:1,scoped_enabled:0,eligible_stores:1,last_legacy_admission:'2026-12-17T20:00:00Z'};
 assert.equal(integrationCardState(p,legacy,null,null,production).status,'Em produção por loja');
 assert.equal(integrationCardState(p,legacy,null,null,null).status,'Produção não consultada');
 assert.equal(integrationCardState(p,legacy,null,null,{...production,legacy_enabled:0}).released,false);
 assert.equal(integrationCardState(p,{...legacy,connector_ready:true,production_approved:true,platform_enabled:true},null,null,null).released,false);
});
