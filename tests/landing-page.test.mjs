import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const html=readFileSync(new URL('../marketing/index.html',import.meta.url),'utf8');
test('landing pricing, legal links and anchors are consistent',()=>{
 const ids=[...html.matchAll(/\bid="([^"]+)"/g)].map(m=>m[1]);
 assert.equal(new Set(ids).size,ids.length);
 for(const m of html.matchAll(/href="#([^"]+)"/g))assert.ok(ids.includes(m[1]),m[1]);
 for(const link of ['/app/','/cadastro/','/sistema/','/termos/','/privacidade/','mailto:suporte@pitacco.com.br'])assert.ok(html.includes('href="'+link+'"'));
 assert.match(html,/data-flex-rate/);assert.match(html,/pitacco_public_plan_offer/);assert.doesNotMatch(html,/Flex \(2%\)/);assert.match(html,/data-fixed-price/);assert.doesNotMatch(html,/fixed=5990/);assert.doesNotMatch(html,/5% sobre|5% de comissão/);
});
test('landing demo, mobile menu and pricing calculator respond correctly',async()=>{
 function element(dataset={},value=''){const events={},attrs={};const classes=new Set();return{dataset,value,events,attrs,textContent:'',hidden:false,classList:{toggle(k,force){const on=force===undefined?!classes.has(k):force;if(on)classes.add(k);else classes.delete(k);return on},remove:k=>classes.delete(k)},addEventListener:(n,f)=>events[n]=f,setAttribute:(n,v)=>attrs[n]=v,querySelectorAll:()=>[]}}
 const ids=Object.fromEntries(['siteMenu','demoScreen','sales','salesValue','flexCost','calcHint'].map(k=>[k,element()]));
 ids.sales.value='5000';
 const toggle=element(),views=['vendas','pedidos','entregas','cardapio','fideliza','financeiro'],buttons=views.map(view=>element({view})),panels=views.map(panel=>element({panel})),side=Array.from({length:6},()=>element());
 const document={getElementById:k=>ids[k],querySelector:()=>toggle,querySelectorAll:k=>k==='.demo-choice'?buttons:k==='[data-panel]'?panels:k==='[data-demo-link]'?[]:side,addEventListener(){}};
 let basis=200,monthly=5990,trial=15,failed=false;const win=element();const client={rpc:async()=>failed?{error:{message:'unavailable'}}:{data:{terms_version:'fixture',plans:[{code:'free',commission_basis_points:basis,available:true},{code:'complete',monthly_cents:monthly,trial_days:trial,available:true}]},error:null}};
 for(const m of html.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/gi))if(!m[0].startsWith('<script type="application/ld+json"'))runInNewContext(m[1].replace(/^\s*import[^\n]*\n/,''),{document,Intl,window:win,createClient:()=>client});
 await new Promise(resolve=>setImmediate(resolve));
 assert.match(ids.flexCost.textContent,/100,00/);assert.match(ids.calcHint.textContent,/40,10/);
 ids.sales.value='2995';ids.sales.events.input();assert.match(ids.calcHint.textContent,/mesmo custo/);
 ids.sales.value='2000';ids.sales.events.input();assert.match(ids.flexCost.textContent,/40,00/);assert.match(ids.calcHint.textContent,/Flex.*19,90/);
 basis=350;win.events.focus();await new Promise(resolve=>setImmediate(resolve));assert.match(ids.flexCost.textContent,/70,00/);assert.match(ids.calcHint.textContent,/Fixo.*10,10/);
 monthly=8990;win.events.focus();await new Promise(resolve=>setImmediate(resolve));assert.match(ids.calcHint.textContent,/Flex.*19,90/);
 failed=true;win.events.focus();await new Promise(resolve=>setImmediate(resolve));assert.equal(ids.flexCost.textContent,'—');assert.match(ids.calcHint.textContent,/indisponíveis/);
 buttons[1].events.click();assert.equal(ids.demoScreen.dataset.activeView,'pedidos');assert.deepEqual(panels.map(p=>p.hidden),[true,false,true,true,true,true]);assert.equal(buttons[1].attrs['aria-pressed'],'true');
 buttons[2].events.click();assert.deepEqual(panels.map(p=>p.hidden),[true,true,false,true,true,true]);
 for(const [index,view] of views.entries()){buttons[index].events.click();assert.equal(ids.demoScreen.dataset.activeView,view);assert.equal(panels.filter(p=>!p.hidden).length,1);assert.equal(panels[index].hidden,false)}
 toggle.events.click();assert.equal(toggle.attrs['aria-expanded'],'true');toggle.events.click();assert.equal(toggle.attrs['aria-expanded'],'false');
});
test('approved modules and plan preselection are present',()=>{
 assert.equal([...html.matchAll(/class="demo-choice(?: is-active)?"/g)].length,6);
 assert.equal([...html.matchAll(/<article class="feature">/g)].length,12);
 for(const label of ['Fideliza+','Caderneta digital','Atendimento presencial','Logística inteligente','iFood','Asaas'])assert.ok(html.includes(label),label);
 assert.match(html,/href="\/cadastro\/\?plano=free"/);assert.match(html,/href="\/cadastro\/\?plano=complete"/);
});
