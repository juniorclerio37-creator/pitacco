import test from 'node:test';import assert from 'node:assert/strict';import {partitionOwnReturns,returnInspectionValid,returnCents,returnConfirmationIssue,updateReturnCondition,returnAutomaticCents,returnFinancialStatus,returnFinancialActions,returnRestockQuantity,beverageRecoveryQuantity} from '../revisions/0.12/web/ownReturnBoard.mjs';
const rows=[{delivery_id:'a',order_id:'1',state:'returning',customer_name:'Ana'},{delivery_id:'b',order_id:'2',state:'at_store'},{delivery_id:'c',order_id:'3',state:'received'}];
test('active returns stay visible and historical returns remain separate',()=>{const p=partitionOwnReturns(rows);assert.equal(p.active.length,2);assert.equal(p.active[0].delivery_id,'b');assert.equal(p.received.length,1);assert.equal(p.orderIds.size,3)});
test('search never reopens underlying normal order',()=>{const p=partitionOwnReturns(rows,'Ana');assert.equal(p.active.length,1);assert.equal(p.orderIds.size,3)});
test('individual item quantities and food safety must reconcile',()=>{const items=[{line:1,quantity:2}],x={line:1,eligible:1,quarantine:0,damaged:1,missing:0,safety_checked:true};assert.equal(returnInspectionValid(items,[x]),true);assert.equal(returnInspectionValid(items,[{...x,safety_checked:false}]),false);assert.equal(returnInspectionValid(items,[{...x,damaged:2}]),false)});
test('money is integer cents and invalid amounts rejected',()=>{assert.equal(returnCents('25,10'),2510);assert.equal(returnCents('-5'),null);assert.equal(returnCents(''),null)});

test('financial state and available actions distinguish decision, authorization and real posting',()=>{
 const row={state:'received',damage_review_pending:true};
 assert.equal(returnFinancialStatus(row),'undecided');assert.equal(returnFinancialActions(row).decide,true);
 const approved={...row,decision:'approved_pending_posting',posted:false};assert.equal(returnFinancialStatus(approved),'authorized');assert.equal(returnFinancialActions(approved).post,true);assert.equal(returnFinancialActions(approved).withdraw,true);
 const posted={...approved,posted:true};assert.equal(returnFinancialStatus(posted),'posted');assert.equal(returnFinancialActions(posted).reverse,true);assert.equal(returnFinancialActions(posted).post,false);
 assert.equal(returnFinancialStatus({...posted,reversed:true}),'reversed');assert.equal(returnFinancialActions({...posted,reversed:true}).reverse,false);
 assert.equal(returnFinancialStatus({...approved,withdrawn:true}),'withdrawn');assert.equal(returnFinancialActions({...approved,withdrawn:true}).post,false);
 assert.equal(returnFinancialStatus({...row,decision:'waived'}),'waived');assert.equal(returnFinancialActions({...row,decision:'waived'}).decide,false);
 assert.equal(returnFinancialStatus({state:'returning',posted:true}),'not_received');
});

test('finished stock credit requires eligible exact product, enabled stock and sanitation; never twice',()=>{const item={finished_product_id:'p',quantity:2},inspection={eligible:1,safety_checked:true},status={enabled:true,restocked:false};assert.equal(returnRestockQuantity(item,inspection,status),1);assert.equal(returnRestockQuantity(item,{...inspection,eligible:3},status),0);assert.equal(returnRestockQuantity(item,{...inspection,safety_checked:false},status),0);assert.equal(returnRestockQuantity({...item,finished_product_id:null},inspection,status),0);assert.equal(returnRestockQuantity(item,inspection,{...status,restocked:true}),0);assert.equal(returnRestockQuantity(item,inspection,{...status,enabled:false}),0)});

test('sealed beverage recovery uses only server-confirmed uncredited units',()=>{const row={product_id:'p',confirmed:3,recovered:1,available:2};assert.equal(beverageRecoveryQuantity(row),2);assert.equal(beverageRecoveryQuantity({...row,available:3}),0);assert.equal(beverageRecoveryQuantity({...row,recovered:3,available:0}),0);assert.equal(beverageRecoveryQuantity({...row,confirmed:2.5}),0);assert.equal(beverageRecoveryQuantity({...row,product_id:null}),0)});

test('return confirmation explains missing discount data; waived and deferred receipt remain available',()=>{
 const state={items:[{line:1,quantity:1}],inspection:[{line:1,eligible:0,quarantine:0,damaged:1,missing:0,safety_checked:false}],decision:'full',loss:'25,00',partial:'',note:'Avaria comprovada',reference:'Ocorrência 123',fault:true,heard:true,basis:'agreement_and_proven_fault'};
 assert.equal(returnConfirmationIssue(state),'');
 for(const [change,expected] of [[{loss:''},'prejuízo'],[{note:'x'},'justificativa'],[{reference:''},'referência'],[{basis:''},'base legal'],[{fault:false},'responsabilidade'],[{heard:false},'notificado'],[{decision:'partial',partial:'30'},'desconto']])assert.ok(returnConfirmationIssue({...state,...change}).includes(expected));
 assert.equal(returnConfirmationIssue({...state,decision:'partial',partial:'15,00'}),'');
 assert.equal(returnConfirmationIssue({...state,decision:'pending',reference:'',fault:false}),'');
 assert.equal(returnConfirmationIssue({...state,decision:'waived',reference:'',fault:false}),'');
 assert.notEqual(returnConfirmationIssue({...state,decision:'pending',inspection:[]}), '');
});

test('selecting apt explicitly records the line assessment without another checkbox',()=>{
 const original={line:1,eligible:0,quarantine:1,damaged:0,missing:0,safety_checked:false};
 const apt=updateReturnCondition(original,'eligible',1,true);
 assert.equal(apt.safety_checked,true);
 assert.equal(returnInspectionValid([{line:1,quantity:1}],[apt]),true);
 assert.equal(updateReturnCondition(apt,'damaged',1,true).safety_checked,false);
 assert.deepEqual(original,{line:1,eligible:0,quarantine:1,damaged:0,missing:0,safety_checked:false});
 const mixed=updateReturnCondition({...original,quarantine:1},'eligible',2);
 assert.equal(returnInspectionValid([{line:1,quantity:3}],[mixed]),true);
 assert.equal(updateReturnCondition(mixed,'eligible',0).safety_checked,false);
});

test('automatic debit multiplies original inclusive unit cents only by damaged or missing quantities',()=>{
 const lines=[{line:1,quantity:3,unit_cents:2350},{line:2,quantity:1,unit_cents:1000}];
 const inspection=[{line:1,eligible:1,quarantine:0,damaged:1,missing:1,safety_checked:true},{line:2,eligible:1,quarantine:0,damaged:0,missing:0,safety_checked:true}];
 assert.equal(returnAutomaticCents(lines,inspection),4700);
 assert.equal(returnAutomaticCents([{...lines[0],unit_cents:null},lines[1]],inspection),null);
 assert.equal(returnAutomaticCents([lines[0],{...lines[1],unit_cents:null}],inspection),4700);
 assert.equal(returnAutomaticCents(lines,[{...inspection[0],missing:2},inspection[1]]),null);
});
