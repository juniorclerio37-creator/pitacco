import {test} from 'node:test';
import assert from 'node:assert/strict';
import {resolveLalamoveEnrolledFixture} from '../supabase/functions/_shared/integration-partner-sandbox-quote-preview.mjs';
const id=n=>'be100000-0000-0000-0000-'+String(n).padStart(12,'0');
test('enrolled dispatch selects only exact server-owned fixture and rejects ambiguity',()=>{
 const c={provider:'lalamove',environment:'sandbox',storeId:id(1),orderId:id(2),credentialRevision:1,accountReference:'fixture'};
 const f={...c,approvedUntil:'2099-01-01T00:00:00Z',dispatchFixture:{sender:{name:'Synthetic A',phone:'+5500000000000'},recipient:{name:'Synthetic B',phone:'+5500000000000'}}};
 assert.deepEqual(resolveLalamoveEnrolledFixture(c,[f]),f.dispatchFixture);
 for(const changed of [{...f,orderId:id(3)},{...f,storeId:id(4)},{...f,credentialRevision:2},{...f,approvedUntil:'2000-01-01T00:00:00Z'}])assert.equal(resolveLalamoveEnrolledFixture(c,[changed]),null);
 assert.equal(resolveLalamoveEnrolledFixture(c,[f,f]),null);
});
