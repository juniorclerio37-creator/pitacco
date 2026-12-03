import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
const read=name=>readFileSync(new URL('../'+name,import.meta.url),'utf8');
test('native merchant uses original artwork and browser keeps its own branding',()=>{
 const source=read('src.jsx');
 assert.match(source,/nativeAvailable\(\)&&!isDriver&&<img className="windows-official-brand" src="\/pitacco-logo\.png"/);
 const logo=readFileSync(new URL('../public/pitacco-logo.png',import.meta.url));
 assert.equal(createHash('sha256').update(logo).digest('hex'),'25eb351e8ded256d0c16b9432796c40b48e7629469a0cd855c4646ba5aa732dc');
});
test('compact order layout is scoped to Windows operational navigation, not cards',()=>{
 const css=read('windows-brand-compact.css');
 assert.match(css,/mn-windows-operational\) .pitacco-pedidos\.windows-cards-only:not\(\.web-compact-orders\)>\.pedidos-tabs/);
 assert.match(css,/grid-column:2;grid-row:1/);
 assert.match(css,/background:linear-gradient\(165deg,var\(--windows-brand-top\)/);
 assert.doesNotMatch(css,/\.pedidos-card(?:[\s.{:#]|$)/);
 assert.match(read('Pedidos.jsx'),/className="windows-order-create" onClick=\{onNewOrder\}/);
});
