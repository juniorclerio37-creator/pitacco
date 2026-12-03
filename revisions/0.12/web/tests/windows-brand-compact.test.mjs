import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {topStatus} from '../windowsTopStatus.mjs';
const read=n=>readFileSync(new URL('../'+n,import.meta.url),'utf8');
test('Windows icon is the existing exact bag paths, not full store logo',()=>{
 const original=read('public/pitacco-brand-013.svg'),icon=read('public/pitacco-windows-icon.svg');
 for(const path of original.matchAll(/<path[^>]+\/>/g)){if(path[0].includes('M190 132'))continue;assert.ok(icon.includes(path[0]))}
 assert.doesNotMatch(icon,/<text/);assert.doesNotMatch(read('src.jsx'),/windows-official-brand/);
 assert.match(read('MerchantNavigation.jsx'),/storeLogoUrl&&!logoFailed/);
});
test('compact layout is Windows-only, no card redesign',()=>{
 const css=read('windows-brand-compact.css');
 assert.match(css,/mn-windows-operational\) .pitacco-pedidos\.windows-cards-only:not\(\.web-compact-orders\)>\.pedidos-tabs/);
 assert.match(css,/grid-column:2;grid-row:1/);assert.match(css,/pitacco-theme-dark/);
 assert.doesNotMatch(css,/\.pedidos-card(?:[\s.{:#]|$)/);
});
test('status never treats missing data as success or closed',()=>{
 const a=topStatus({});assert.ok(a.every(x=>x[2]==='warn'));
 const b=topStatus({connection:'connected',hours:{current:{open:false}},alerts:'stale',print:{enabled:true,sectors:[{printer:'P',enabled:true}],printers:['P'],jobs:[{state:'uncertain'}]}});
 assert.deepEqual(b.map(x=>x[1]),['Conectado','Loja fechada','Impressão: atenção','Alertas: atenção']);
 const c=topStatus({hoursFault:true,hours:{current:{open:true}},print:{enabled:true,sectors:[],printers:[],jobs:[]}});assert.equal(c[1][1],'Loja a verificar');assert.equal(c[2][1],'Verificar impressora');
});
