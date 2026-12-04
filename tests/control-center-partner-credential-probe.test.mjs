import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {probePartnerSandbox,validatePartnerCredentialFields} from '../supabase/functions/_shared/integration-partner-credential-probe.mjs';
const time=1716535425000,now=()=>time;
test('Uber OAuth verifies credentials without claiming environment or account ownership',async()=>{
 const fields={customer_id:'f1000000-0000-0000-0000-000000000001',client_id:'test-id',client_secret:'test-secret'};
 const result=await probePartnerSandbox('uber-direct',fields,{now,fetcher:async(url,o)=>{
  assert.equal(url,'https://auth.uber.com/oauth/v2/token');assert.equal(o.method,'POST');
  return Response.json({access_token:'private-token',token_type:'Bearer',scope:'eats.deliveries',expires_in:2592000});
 }});
 assert.equal(result.authenticated,true);assert.equal(result.environment_verified,false);assert.equal(result.account_verified,false);assert.equal(result.homologated,false);assert.ok(!JSON.stringify(result).includes('private-token'));
});
test('Lalamove signed city lookup requires test keys and never creates orders',async()=>{
 const fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
 const r=await probePartnerSandbox('lalamove',fields,{now,fetcher:async(url,o)=>{
  assert.equal(url,'https://rest.sandbox.lalamove.com/v3/cities');assert.equal(o.method,'GET');assert.equal(o.headers.Authorization,'hmac '+fields.api_key+':'+time+':'+createHmac('sha256',fields.api_secret).update(time+'\r\nGET\r\n/v3/cities\r\n\r\n').digest('hex'));
  return Response.json({data:[{locode:'BR RIO',name:'Rio',services:[]}]});
 }});
 assert.equal(r.environment_verified,true);assert.equal(r.city_count,1);assert.equal(r.homologated,false);
 assert.equal(validatePartnerCredentialFields('lalamove',{...fields,api_key:'pk_prod_fixture'}),false);
 assert.equal(validatePartnerCredentialFields('lalamove',{...fields,extra:'bad'}),false);
});
