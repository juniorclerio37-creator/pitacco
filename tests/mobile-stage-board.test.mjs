import {tabletAcceptanceMode,tabletMainStageIds} from '../revisions/0.12/web/mobileStageBoard.mjs';
import test from 'node:test';import assert from 'node:assert/strict';import {mobileStageGroups,mobileSectionExpanded,mobileAttentionSnapshot,mobileNewAttentionStages,reopenMobileStages} from '../revisions/0.12/web/mobileStageBoard.mjs';
const rows=['analysis','preparing','ready','delivery','scheduled','completed','cancelled','rejected','historical'].map((state,i)=>({id:String(i),state}));
const returns={orderIds:new Set(['3']),active:[{delivery_id:'r',order_id:'3'}],received:[{delivery_id:'done',order_id:'old'}]};
test('all operational and history stages exist simultaneously with unique orders',()=>{const groups=mobileStageGroups(rows,o=>o.state,()=>0,returns);assert.equal(groups.length,9);assert.equal(groups.find(g=>g.id==='cancelled').items.length,2);assert.equal(groups.find(g=>g.id==='completed').items.length,1);assert.equal(groups.find(g=>g.id==='scheduled').items.length,1);assert.equal(groups.flatMap(g=>g.items).length,8);assert.equal(groups.find(g=>g.id==='delivery').items.length,0);assert.equal(groups.find(g=>g.id==='delivery').returns.length,1);assert.equal(groups.find(g=>g.id==='returned').returns.length,1)});
test('empty stages remain visible and collapse is independent',()=>{assert.equal(mobileStageGroups([],o=>o.state,()=>0,{orderIds:new Set(),active:[],received:[]}).length,8);assert.equal(mobileSectionExpanded({},'analysis'),true);assert.equal(mobileSectionExpanded({analysis:true},'analysis'),false);assert.equal(mobileSectionExpanded({analysis:true},'delivery'),true)});

test('new pending order replaces one that advanced without losing attention',()=>{const r={orderIds:new Set(),active:[],received:[]};const before=mobileAttentionSnapshot([{id:'a',state:'analysis'}],o=>o.state,r);const after=mobileAttentionSnapshot([{id:'a',state:'preparing'},{id:'b',state:'analysis'}],o=>o.state,r);assert.deepEqual(mobileNewAttentionStages(before,after),['preparing','analysis']);assert.deepEqual(reopenMobileStages({analysis:true,preparing:true,ready:true},mobileNewAttentionStages(before,after)),{analysis:false,preparing:false,ready:true})});
test('return arrival reopens delivery once and never reopens from repeated poll',()=>{const r={orderIds:new Set(['a']),active:[{delivery_id:'d',state:'returning'}]};const before=mobileAttentionSnapshot([{id:'a',state:'delivery'}],o=>o.state,r);const after=mobileAttentionSnapshot([],(o)=>o.state,{...r,active:[{delivery_id:'d',state:'at_store'}]});assert.deepEqual(mobileNewAttentionStages(before,after),['delivery']);assert.deepEqual(mobileNewAttentionStages(after,after),[]);const closed={delivery:true};assert.equal(reopenMobileStages(closed,[]),closed)});
test('completed and cancelled orders never force operational sections open',()=>{const r={orderIds:new Set(),active:[]};const after=mobileAttentionSnapshot([{id:'a',state:'completed'},{id:'b',state:'cancelled'}],o=>o.state,r);assert.equal(after.size,0)});

test('tablet lanes follow all enabled origins, never hide manual or uncertain acceptance',()=>{
 assert.equal(tabletAcceptanceMode([{enabled:true,mode:'automatic'},{enabled:false,mode:'manual'}]),'automatic');
 assert.equal(tabletAcceptanceMode([{enabled:true,mode:'automatic'},{enabled:true,mode:'manual'}]),'mixed');
 assert.equal(tabletAcceptanceMode([]),'unknown');
 assert.equal(tabletAcceptanceMode(null),'unknown');
 assert.deepEqual(tabletMainStageIds('automatic'),['preparing','ready','delivery']);
 assert.deepEqual(tabletMainStageIds('automatic',true),['preparing','ready','delivery']);
 for(const mode of ['manual','mixed','unknown']){
  assert.deepEqual(tabletMainStageIds(mode),['analysis','preparing','ready']);
  assert.deepEqual(tabletMainStageIds(mode,true),['analysis','preparing','ready','delivery']);
 }
});
