import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('integration hub retains provider-specific controls and safe status labels',()=>{
 const src=read('revisions/0.12/web/ProviderCandidates.jsx');
 for(const name of ['Firebase','iFood','99Food','Asaas','PagBank','Mercado Pago'])assert.ok(src.includes(name),name);
 for(const action of ['Salvar para teste','Testar conexão','Verificar vínculos das lojas','Restaurar chave anterior'])assert.ok(src.includes(action),action);
 assert.match(src,/access\?\.aal==='aal2'/);
 assert.match(src,/aria-pressed=\{provider===id\}/);
 assert.doesNotMatch(src,/WhatsApp/);
});
test('merchant card layout retains official iFood onboarding and routes payments to existing workspace',()=>{
 const src=read('revisions/0.12/web/MerchantModern.jsx');
 const hub=src.slice(src.indexOf('export function ModernIntegrations'),src.indexOf('function Kpi'));
 assert.match(hub,/<IfoodConnections client=\{client\} storeId=\{storeId\} canRead=\{manager\}/);
 assert.match(hub,/Homologação pendente/);
 assert.match(hub,/onMenu\(open\)/);
 assert.doesNotMatch(hub,/WhatsAppSettings|client_secret|access_token/);
 const payments=read('revisions/0.12/web/StorefrontSettings.jsx');
 assert.match(payments,/<PaymentHomologation client=\{client\} store=\{storeId\}/);
});
