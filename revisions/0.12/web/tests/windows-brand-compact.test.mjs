import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {topStatus} from '../windowsTopStatus.mjs';
import {summarizeWindowsQueue,currentQueueHealth} from '../windowsQueueHealth.mjs';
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
 const b=topStatus({connection:'connected',hours:{current:{open:false}},alerts:'stale',print:{enabled:true,sectors:[{printer:'P',enabled:true}],printers:['P'],queue:{attention:true}}});
 assert.deepEqual(b.map(x=>x[1]),['Conectado','Loja fechada','Impressão: atenção','Alertas: atenção']);
 const c=topStatus({hoursFault:true,hours:{current:{open:true}},print:{enabled:true,sectors:[],printers:[],queue:{attention:false}}});assert.equal(c[1][1],'Loja a verificar');assert.equal(c[2][1],'Verificar impressora');
});

test('operational indicator consumes only the guarded queue summary and expires it',()=>{
 const msg={storeId:'a',at:1000,health:summarizeWindowsQueue([{state:'uncertain'}])};
 assert.deepEqual(currentQueueHealth(msg,'a',2000),{attention:true});
 assert.equal(currentQueueHealth(msg,'b',2000),null);
 assert.equal(currentQueueHealth(msg,'a',10000),null);
 assert.equal(currentQueueHealth({...msg,health:null},'a',2000),null);
 assert.deepEqual(summarizeWindowsQueue([]),{attention:false});
 assert.doesNotMatch(read('WindowsTopStatus.jsx'),/list_jobs|set_active_store/);
 assert.match(read('Operations.jsx'),/waitForNativePrintStore\(\)\|\|stopped\)return;const local=await invoke\('list_jobs'\)/);
 assert.match(read('Operations.jsx'),/publishWindowsQueueHealth\(storeId,local.filter/);
});

test('old failures no longer permanently mark printer attention; history is not modified',()=>{
 const now=1760000000000,seconds=now/1000;
 const jobs=Object.freeze([Object.freeze({id:'old',state:'error',printer:'P',updated_at:seconds-3600,error:'offline'})]);
 assert.deepEqual(summarizeWindowsQueue(jobs,now),{attention:false});
 assert.equal(jobs[0].state,'error');
 assert.deepEqual(summarizeWindowsQueue([{state:'error',printer:'P',updated_at:seconds-5,error:'Pedido fora da fila automática atual. Solicite nova reimpressão se necessário.'}],now),{attention:false});
});
test('recent failures recover only after later successful submission to the same printer',()=>{
 const now=1760000000000,seconds=now/1000;
 const failure={state:'error',printer:'P',updated_at:seconds-20,error:'offline'};
 const sent={state:'submitted',printer:'P',updated_at:seconds-5};
 assert.deepEqual(summarizeWindowsQueue([failure],now),{attention:true});
 assert.deepEqual(summarizeWindowsQueue([failure,sent],now),{attention:false});
 assert.deepEqual(summarizeWindowsQueue([failure,{...sent,printer:'Kitchen'}],now),{attention:true});
 assert.deepEqual(summarizeWindowsQueue([{...failure,state:'uncertain'},sent],now),{attention:false});
 assert.deepEqual(summarizeWindowsQueue([failure,{...sent,updated_at:failure.updated_at}],now),{attention:true});
 assert.deepEqual(summarizeWindowsQueue([{...failure,updated_at:seconds+1}],now),{attention:true});
 assert.deepEqual(summarizeWindowsQueue([{state:'uncertain'}],now),{attention:true});
 const queue=read('src-tauri/src/queue.rs');
 assert.match(queue,/spool_id,printer,updated_at FROM jobs WHERE store_id=/);
});

test('Windows live board fills the viewport and each stage scrolls independently',()=>{
 const css=read('windows-brand-compact.css');
 assert.match(css,/height:100vh;height:100dvh;min-height:0;display:flex;flex-direction:column/);
 assert.match(css,/grid-template-rows:auto auto auto auto minmax\(0,1fr\)/);
 assert.match(css,/grid-row:5;display:flex;min-height:0/);
 assert.match(css,/grid-template-rows:minmax\(0,1fr\)/);
 assert.match(css,/min-height:0;overflow-y:auto;overscroll-behavior-y:contain/);
 assert.match(css,/:not\(\.web-compact-orders\):not\(\.mobile-order-board\):has\(>\.pedidos-split>\.pedidos-kanban\)/);
});

test('viewport ancestor selectors do not nest :has, which Chromium rejects',()=>{
 const css=read('windows-brand-compact.css').split('/* Windows live board:')[1];
 assert.ok(css);
 // Match parentheses, not the entire selector: sequential :has() is valid.
 for(const selector of css.matchAll(/([^{}]+)\{/g)){
  const stack=[];const value=selector[1];
  for(let i=0;i<value.length;i++){
   if(value[i]==='('){const isHas=value.slice(i-4,i)===':has';if(isHas)assert.ok(!stack.includes(true),'Nested :has: '+value);stack.push(isHas)}
   else if(value[i]===')')stack.pop();
  }
 }
 assert.match(css,/main:has\(>section:not\(\[hidden\]\) [^{}]*?\.mobile-order-board\)>\.pedidos-split>\.pedidos-kanban\)/);
});
