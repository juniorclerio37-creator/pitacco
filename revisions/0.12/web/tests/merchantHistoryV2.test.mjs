import test from 'node:test';
import assert from 'node:assert/strict';
import {readHistoryPage,collectHistoryExport,csvCell,historyCsv,historyReportRows,historyBrand} from '../merchantHistoryV2.mjs';

const filter={from:'2026-12-04',to:'2026-12-18',status:'all',origin:'all',query:'',account:'all'};
const id='40000000-0000-4000-8000-000000000001';
const row=n=>({order_data:{id:'order-'+n,source:'99food',created_at:'2026-12-17T20:00:00Z',gross:30.04,receipt:{display_number:String(n),logistics:'marketplace',marketplace_connection_id:id,marketplace_identity:{connection_id:id,provider:'99food',name:'Marca A'}}},order_stage:'completed',delivery_data:null});
const makeData=(total,rows)=>({total,rows,accounts:[{connectionId:id,provider:'99food',name:'Marca A'}],has_unidentified:false});
test('account filter and exact total from v2, no slicing before account filtering',async()=>{
 const client={rpc:async(name,args)=>{assert.equal(name,'pitacco_merchant_order_history_v2');assert.equal(args.p_account,id);assert.equal(args.p_offset,50);return {data:makeData(102,Array.from({length:51},(_,i)=>row(i+50)))}}};
 const p=await readHistoryPage(client,'store',{...filter,account:id},50);
 assert.equal(p.rows.length,50);assert.equal(p.total,102);assert.equal(p.more,true);assert.equal(p.accounts[0].name,'Marca A');
});
test('legacy fallback only when endpoint absent, never authorization or an account-specific filter',async()=>{
 let calls=0;const client={rpc:async(name)=>{calls++;return name.endsWith('_v2')?{error:{code:'PGRST202'}}:{data:[row(1)]}}};
 const result=await readHistoryPage(client,'store',filter);assert.equal(result.legacy,true);assert.equal(result.total,null);assert.equal(calls,2);
 await assert.rejects(readHistoryPage(client,'store',{...filter,account:id}));assert.equal(calls,3);
 await assert.rejects(readHistoryPage({rpc:async()=>({error:{code:'42501'}})},'store',filter));
 await assert.rejects(readHistoryPage({rpc:async()=>({data:null})},'store',filter));
});
test('exports all pages, no duplicate lookahead and stops on changing/oversized results',async()=>{
 const data=Array.from({length:405},(_,i)=>row(i+1));let calls=0;
 const client={rpc:async(name,args)=>{calls++;return {data:makeData(data.length,data.slice(args.p_offset,args.p_offset+args.p_limit+1))}}};
 const exported=await collectHistoryExport(client,'store',filter);assert.equal(exported.length,405);assert.equal(calls,3);
 await assert.rejects(collectHistoryExport({rpc:async()=>({data:makeData(5001,[row(1)])})},'store',filter),/5.000/);
 await assert.rejects(collectHistoryExport({rpc:async(name,args)=>({data:makeData(args.p_offset?404:405,data.slice(args.p_offset,args.p_offset+args.p_limit+1))})},'store',filter),/mudou/);
});
test('report uses immutable brand, no phone, address, internal order ID or formula execution',()=>{
 const r=row(1);r.order_data.receipt.customer_phone='PRIVATE_PHONE';r.order_data.receipt.address='PRIVATE_ADDRESS';
 const report=historyReportRows([r]);assert.equal(report[0][3],'Marca A');
 assert.equal(csvCell('=HYPERLINK("x")'),'"\'=HYPERLINK(""x"")"');
 assert.equal(csvCell('  +2'),'"\'  +2"');
 assert.equal(csvCell('A;B'),'"A;B"');
 const csv=historyCsv([r]);assert.ok(csv.startsWith('\uFEFF'));assert.ok(!csv.includes('PRIVATE_PHONE')&&!csv.includes('PRIVATE_ADDRESS')&&!csv.includes('order-1'));
 r.order_data.receipt.marketplace_identity.connection_id='other';
 assert.equal(historyReportRows([r])[0][3],'Não identificada');
});

test('verified legacy account is explicitly current name, never replaces immutable brand',()=>{
 const r=row(1);
 r.history_account={connectionId:id,provider:'99food',name:'Conta atual',evidence:'legacy_provider_link'};
 assert.equal(historyBrand(r),'Marca A');
 delete r.order_data.receipt.marketplace_identity;
 delete r.order_data.receipt.marketplace_connection_id;
 assert.equal(historyBrand(r),'Conta atual (nome atual da conta)');
 assert.equal(historyReportRows([r])[0][3],'Conta atual (nome atual da conta)');
 assert.ok(historyCsv([r]).includes('nome atual da conta'));
 r.history_account.provider='ifood';assert.equal(historyBrand(r),'');
 r.history_account.provider='99food';r.history_account.evidence='guess';assert.equal(historyBrand(r),'');
});
