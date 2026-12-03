import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials,openCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {get99EntregaToken,probe99Entrega} from '../supabase/functions/_shared/integration-99entrega-auth.mjs';
const key=()=>crypto.getRandomValues(new Uint8Array(32));
const context={provider:'99entrega',environment:'sandbox',storeId:'f4200000-0000-0000-0000-000000000001',revision:1};
const fields={client_id:'fixture-client',client_secret:'fixture-secret'};
test('vault encrypts with unique IVs and authenticates provider, environment, store, revision and key id',async()=>{
 const master=key(),envelope=await sealCredentials(fields,context,'v1',master),second=await sealCredentials(fields,context,'v1',master);
 assert.notEqual(envelope.iv,second.iv);assert.notEqual(envelope.ciphertext,second.ciphertext);
 assert.ok(!JSON.stringify(envelope).includes('fixture-secret'));
 assert.deepEqual(await openCredentials(envelope,context,async id=>{assert.equal(id,'v1');return master}),fields);
 for(const changed of [{provider:'99food'},{environment:'production'},{storeId:null},{revision:2}]){
  await assert.rejects(openCredentials(envelope,{...context,...changed},async()=>master),/credential_decryption_failed/);
 }
 await assert.rejects(openCredentials({...envelope,key_id:'v2'},context,async()=>master),/credential_decryption_failed/);
 await assert.rejects(openCredentials(envelope,context,async()=>key()),/credential_decryption_failed/);
 const tampered=Uint8Array.from(atob(envelope.ciphertext),c=>c.charCodeAt(0));tampered[0]^=1;
 await assert.rejects(openCredentials({...envelope,ciphertext:btoa(String.fromCharCode(...tampered))},context,async()=>master),/credential_decryption_failed/);
 await assert.rejects(sealCredentials(fields,context,'v1',new Uint8Array(16)),/invalid_key/);
});
test('99Entrega token exchange is fixed, scoped and never returns tokens to UI probe',async()=>{
 const now=()=>1000;
 const fetcher=async(url,options)=>{
  assert.equal(url,'https://entrega-api.99app.com/oauth/v1/token');assert.equal(options.method,'POST');assert.equal(options.redirect,'error');
  assert.deepEqual(JSON.parse(options.body),{...fields,grant_type:'client_credentials',scope:'entrega.order'});
  return Response.json({errno:0,data:{access_token:'fixture-token',expires_in:7200,token_type:'Bearer',scope:'entrega.order'}});
 };
 const token=await get99EntregaToken(fields,{fetcher,now});assert.equal(token.expiresAt,7201000);
 const result=await probe99Entrega(fields,{fetcher,now});assert.equal(result.authenticated,true);assert.equal(result.environment_verified,false);assert.equal(result.homologated,false);assert.ok(!JSON.stringify(result).includes('fixture-token'));
});
test('99Entrega probe fails closed and does not echo errors containing secrets',async()=>{
 await assert.rejects(probe99Entrega(fields,{fetcher:async()=>Response.json({errno:1,errmsg:'fixture-secret'})}),/^Error: credentials_or_scope_rejected$/);
 await assert.rejects(probe99Entrega(fields,{fetcher:async()=>Response.json({errno:0,data:{access_token:'a',expires_in:7200,token_type:'Bearer',scope:'other'}})}),/invalid_provider_response/);
 await assert.rejects(probe99Entrega(fields,{fetcher:async()=>{throw Error('fixture-secret')}}),/^Error: provider_unavailable$/);
});
