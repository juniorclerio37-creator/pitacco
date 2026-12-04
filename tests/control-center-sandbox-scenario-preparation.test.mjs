import {test} from 'node:test';
import assert from 'node:assert/strict';
import {prepareApprovedDeliveryScenario} from '../supabase/functions/_shared/integration-sandbox-scenario-preparation.mjs';
const id=n=>'f7000000-0000-0000-0000-'+String(n).padStart(12,'0'),now=Date.parse('2026-12-04T12:00:00Z');
const scope={authorized:true,environment:'sandbox',storeId:id(1),provider:'lalamove',receiverId:id(2),credentialRevision:1,accountReference:'a'.repeat(64),serviceMappings:[{cityCode:'BR_RIO',serviceType:'MOTO',vehicle:'moto',credentialRevision:1,environment:'sandbox',accountFingerprint:'a'.repeat(64),serviceVerified:true}]};
const f={provider:'lalamove',storeId:id(1),credentialRevision:1,accountReference:scope.accountReference,approvedUntil:'2026-12-04T13:00:00Z',orderId:id(3),orderFingerprint:'b'.repeat(64),cityCode:'BR_RIO',pickup:{address:'Synthetic A',lat:-22,lng:-43},dropoff:{address:'Synthetic B',lat:-22.01,lng:-43},dispatchFixture:{sender:{name:'Synthetic A',phone:'+5521000000000'},recipient:{name:'Synthetic B',phone:'+5521000000000'}}};
test('preparation verifies current approved synthetic order and rejects changed or ambiguous fixtures',async()=>{
 let calls=0;const input={scope,provider:'lalamove',storeId:id(1),partnerFixtures:[f],flags:{partnerQuote:true,lalamoveEnroll:true},now,rpc:async(name,args)=>{calls++;assert.equal(name,'pitacco_lalamove_sandbox_prepare');assert.equal(args.p_order,id(3));return true}};
 assert.equal((await prepareApprovedDeliveryScenario(input)).state,'prepared');
 assert.equal((await prepareApprovedDeliveryScenario({...input,partnerFixtures:[f,f]})).reason,'fixture_unavailable');
 assert.equal((await prepareApprovedDeliveryScenario({...input,scope:{...scope,credentialRevision:2}})).reason,'fixture_unavailable');
 assert.equal((await prepareApprovedDeliveryScenario({...input,rpc:async()=>false})).reason,'synthetic_order_changed');assert.equal(calls,1);
});
test('Uber remains comparative; no scenario approval or provider call is invented',async()=>{
 const s={...scope,provider:'uber-direct',accountReference:id(4)};
 const p={...f,provider:'uber-direct',accountReference:id(4),pickup:{street:'Synthetic A',city:'Test',state:'RJ',cep:'00000-000'},dropoff:{street:'Synthetic B',city:'Test',state:'RJ',cep:'00000-000'}};
 const d=await prepareApprovedDeliveryScenario({scope:s,provider:s.provider,storeId:id(1),partnerFixtures:[p],flags:{partnerQuote:true},now});
 assert.equal(d.reason,'comparison_only');assert.equal(d.provider_called,false);assert.deepEqual(d.vehicles,[]);
});
