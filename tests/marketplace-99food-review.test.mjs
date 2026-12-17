import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {valid99Invitation,review99State} from '../revisions/0.12/web/marketplace99Review.mjs';
const url='https://merchant.99app.com/pt-BR/authorize?invite=fixture';
test('only HTTPS provider invitation links are accepted',()=>{
 assert.equal(valid99Invitation(url),true);
 for(const v of [null,'','javascript:alert(1)','http://merchant.99app.com/x','https://merchant.99app.com.evil.test/x','https://merchant.99app.com@evil.test/x','https://evil.test/https://merchant.99app.com/x','https://merchant.99app.com:444/x','https://merchant.99app.com\\@evil.test/x','https://merchant.99app.com/a b','https://99app.com/x'])assert.equal(valid99Invitation(v),false,String(v));
});
test('admin review is never interpreted as activation',()=>{
 assert.equal(review99State({state:'pending'},{review_state:'awaiting',authorization_url:url}),'awaiting');
 assert.equal(review99State({state:'pending'},{review_state:'awaiting',authorization_url:'https://evil.test/x'}),'pending');
 assert.equal(review99State({state:'pending'},{review_state:'rejected'}),'rejected');
 assert.equal(review99State({state:'authorized'},{verified:false,scope_enabled:true}),'authorized');
 assert.equal(review99State({state:'authorized'},{verified:true,scope_enabled:false}),'paused');
 assert.equal(review99State({state:'authorized'},{verified:true,scope_enabled:true}),'active');
 assert.equal(review99State({state:'paused'},{verified:true,scope_enabled:true}),'paused');
});
test('review SQL is restricted to owners and store managers, never mutates operational tables',()=>{
 const sql=readFileSync(new URL('../infra/multilojas/owner_99food_requests.sql',import.meta.url),'utf8');
 assert.match(sql,/pitacco_is_platform_owner\(\) IS DISTINCT FROM TRUE/);
 assert.match(sql,/is_store_manager\(p_store\) IS DISTINCT FROM TRUE/);
 assert.match(sql,/c\.store_id=p_store AND c\.provider='99food'/);
 assert.match(sql,/c\.state='pending' FOR UPDATE/);
 assert.match(sql,/ENABLE ROW LEVEL SECURITY/);
 assert.doesNotMatch(sql,/(UPDATE|INSERT INTO|DELETE FROM) pitacco_private\.marketplace_(connections|99food_scope|99food_runtime|intake_rollout)_v2/i);
 const ui=readFileSync(new URL('../revisions/0.12/web/Owner99FoodRequests.jsx',import.meta.url),'utf8');
 assert.match(ui,/pitacco_owner_99food_review_v2/);
 const merchant=readFileSync(new URL('../revisions/0.12/web/MarketplaceAccountsPanel.jsx',import.meta.url),'utf8');
 assert.match(merchant,/pitacco_merchant_99food_review_v2/);
 assert.match(merchant,/state==='awaiting'/);
});
test('generating, failure and expiry never show authorization',()=>{
 for(const state of ['generating','invite_failed','expired'])assert.equal(review99State({state:'pending'},{review_state:state,authorization_url:url}),state);
 assert.equal(review99State({state:'pending'},{review_state:'awaiting',authorization_url:url,expires_at:'2000-01-01T00:00:00Z'}),'expired');
});
