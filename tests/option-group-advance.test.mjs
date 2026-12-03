import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {reachesOptionMaximum,advanceOptionGroup} from '../revisions/0.12/web/optionGroupAdvance.mjs';
test('advance exactly on a new selection reaching the maximum',()=>{
 for(const [before,after,max,expected] of [[0,1,1,true],[1,2,2,true],[0,1,2,false],[2,1,2,false],[2,2,2,false],[0,0,0,false],[1,3,2,false],[0,1,NaN,false]])assert.equal(reachesOptionMaximum(before,after,max),expected);
 assert.equal(advanceOptionGroup(null,0,1,1),false);
});
test('scroll stays inside the product modal and skips absent groups',()=>{
 const calls=[];const body={};const scroller={parentElement:body,scrollHeight:900,clientHeight:300,scrollTop:20,getBoundingClientRect:()=>({top:100}),scrollTo:v=>calls.push(v)};
 const root={contains:()=>true,querySelectorAll:()=>[first,empty,next,last]};
 const first={isConnected:true,closest:()=>root,querySelector:()=>({})},empty={querySelector:()=>null},next={isConnected:true,parentElement:scroller,querySelector:()=>({}),getBoundingClientRect:()=>({top:480})},last={isConnected:true,closest:()=>root,querySelector:()=>({})};
 const saved={document:globalThis.document,getComputedStyle:globalThis.getComputedStyle,requestAnimationFrame:globalThis.requestAnimationFrame,matchMedia:globalThis.matchMedia};
 try{Object.assign(globalThis,{document:{body},getComputedStyle:()=>({overflowY:'auto'}),requestAnimationFrame:fn=>fn(),matchMedia:()=>({matches:true})});
 assert.equal(advanceOptionGroup({closest:()=>first},0,1,2),false);
 assert.equal(advanceOptionGroup({closest:()=>first},1,2,2),true);
 assert.deepEqual(calls,[{top:388,behavior:'instant'}]);
 assert.equal(advanceOptionGroup({closest:()=>last},0,1,1),false);
 assert.equal(calls.length,1);
 }finally{for(const [k,v] of Object.entries(saved)){if(v===undefined)delete globalThis[k];else globalThis[k]=v}}
});
test('shared merchant POS and pizza builder use the same option advance helper; public menu already has equivalent logic',()=>{
 const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
 for(const f of ['MerchantNewOrder.jsx','PizzaBuilder.jsx','StaffKitchenWorkspace.jsx']){const s=read('revisions/0.12/web/'+f);assert.ok(s.includes('advanceOptionGroup('));assert.ok(s.includes('data-option-flow'));assert.ok(s.includes('data-option-step'))}
 const menu=read('marketing/cardapio.html');assert.ok(menu.includes('advanceCompletedOptionGroup(row,previousCount)'));assert.ok(menu.includes('row.selectedCount!==Number(row.group.max)'));
});
