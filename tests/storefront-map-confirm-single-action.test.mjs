import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
const html=readFileSync(new URL('../marketing/cardapio.html',import.meta.url),'utf8');
const code=html.match(/<script type="module">([\s\S]*?)<\/script>/)?.[1];
test('V2 confirms address with one map confirmation, preserving validated quote',()=>{
 assert.ok(code,'Storefront module must exist');
 assert.match(code,/\$\('confirmDeliveryMap'\)\.onclick=async\(\)=>/);
 assert.match(code,/const shouldAdvance=v2Only\(\)&&v2CurrentStage==='address'&&\$\('fulfillment'\)\.value==='delivery'/);
 assert.match(code,/selectDeliveryPoint\(chosenPoint\);\s*closeDeliveryMap\(\);/);
 assert.match(code,/await v2AdvanceCheckout\(\)/);
 assert.match(code,/if\(!await requestDeliveryQuote\(true\)\)/);
 assert.match(code,/if\(!v2QuoteCurrent\(\)\)/);
 assert.match(code,/v2ShowCheckoutStage\('payment'\)/);
 assert.match(code,/Confirmar localização e continuar/);
});
test('delivery map confirmation has no JS syntax errors',()=>{
 // Use Node to parse as ECMAScript module; no browser API needed to check syntax.
 const r=spawnSync(process.execPath,['--input-type=module','--check'],{input:code,encoding:'utf8'});
 assert.equal(r.status,0,r.stderr);
});
