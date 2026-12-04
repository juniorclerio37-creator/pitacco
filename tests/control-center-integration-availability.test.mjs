import {test} from 'node:test';
import assert from 'node:assert/strict';
import {merchantIntegrationState,canStartIntegrationOperation,merchantIntegrationCatalog} from '../revisions/0.12/web/integrationAvailability.mjs';
const approved={provider:'99entrega',connector_ready:true,production_approved:true,platform_enabled:true,store_eligible:true};
test('platform release exposes the service but does not connect or activate the store',()=>{
 assert.equal(merchantIntegrationState(approved),'available');
 assert.equal(canStartIntegrationOperation(approved),false);
 assert.equal(merchantIntegrationState({...approved,connected:true}),'attention');
 assert.equal(merchantIntegrationState({...approved,connected:true,credentials_verified:true}),'connected');
 assert.equal(canStartIntegrationOperation({...approved,connected:true,credentials_verified:true,store_enabled:true}),true);
});
test('global suspension overrides local opt-in and preserves connected status',()=>{
 const active={...approved,connected:true,credentials_verified:true,store_enabled:true};
 for(const field of ['platform_enabled','store_eligible']){
  assert.equal(merchantIntegrationState({...active,[field]:false}),'paused');
  assert.equal(canStartIntegrationOperation({...active,[field]:false}),false);
 }
 for(const field of ['connector_ready','production_approved']){
  assert.equal(canStartIntegrationOperation({...active,[field]:false}),false);
 }
 assert.equal(merchantIntegrationState({...approved,platform_enabled:false}),'hidden');
});
test('platform-only and unknown services cannot appear as merchant connections',()=>{
 for(const provider of ['asaas','firebase','google-maps','geoapify','sendpulse','sms','unknown'])assert.equal(merchantIntegrationState({...approved,provider}),'hidden');
 assert.deepEqual(merchantIntegrationCatalog([{...approved,secret:'never project this'}]),[{provider:'99entrega',state:'available'}]);
 assert.deepEqual(merchantIntegrationCatalog(null),[]);
});
