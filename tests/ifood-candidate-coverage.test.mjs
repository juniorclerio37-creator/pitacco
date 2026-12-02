import test from 'node:test';
import assert from 'node:assert/strict';
import {checkIfoodCoverage} from '../supabase/functions/pitacco-provider-candidate-test/ifood-coverage.mjs';
const a='11111111-1111-4111-8111-111111111111',b='22222222-2222-4222-8222-222222222222';
const legacy={client_id:'old-fixture',client_secret:'old-secret-fixture'};
const candidate={credentials:{client_id:'old-fixture',client_secret:'new-secret-fixture'}};
function fixture({deny=false,invalid=false,failToken=false}={}){
 const calls=[];
 return {calls,fetcher:async(url,options)=>{
 calls.push({url,method:options.method||'GET'});
 if(url.endsWith('/oauth/token'))return Response.json(failToken?{}:{accessToken:'private-token-fixture'},{status:failToken?401:200});
 if(url.endsWith(b)&&deny)return Response.json({},{status:403});
 return Response.json({id:invalid?a:url.split('/').pop()});
 }};
}
test('same app with changed signing secret reports coverage without activation',async()=>{
 const f=fixture();const result=await checkIfoodCoverage({candidate,legacy,merchants:[a,b],fetcher:f.fetcher});
 assert.equal(result.authenticated,true);assert.equal(result.same_application,true);assert.equal(result.signing_secret_unchanged,false);assert.equal(result.confirmed,2);assert.equal(result.activation_allowed,false);
 assert.equal(f.calls.filter(x=>x.method==='POST').length,1);assert.ok(f.calls.every(x=>x.url.startsWith('https://merchant-api.ifood.com.br/')));
 assert.doesNotMatch(JSON.stringify(result),/secret-fixture|private-token-fixture/);
});
test('denied and mismatched merchant identities are not counted',async()=>{
 for(const opts of [{deny:true},{invalid:true}]){const f=fixture(opts);const d=await checkIfoodCoverage({candidate,legacy,merchants:[a,b],fetcher:f.fetcher});assert.equal(d.confirmed,1);assert.equal(d.unconfirmed,1);assert.equal(d.activation_allowed,false);}
});
test('failed OAuth never queries merchants and oversized scope fails closed',async()=>{
 const f=fixture({failToken:true});const d=await checkIfoodCoverage({candidate,legacy,merchants:[a,b],fetcher:f.fetcher});assert.equal(d.authenticated,false);assert.equal(f.calls.length,1);
 await assert.rejects(()=>checkIfoodCoverage({candidate,legacy,merchants:Array(21).fill(a),fetcher:f.fetcher}));assert.equal(f.calls.length,1);
});
