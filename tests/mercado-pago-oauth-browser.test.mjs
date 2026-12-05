import test from 'node:test';
import assert from 'node:assert/strict';
import {prepareMpRedirect,takeMpCallback,validMpStatus,mpOAuthEndpoint,MP_CALLBACK,MP_PENDING_KEY} from '../revisions/0.12/web/mercadoPagoOAuthBrowser.mjs';
const origin='https://app.pitacco.com.br',store='10000000-0000-4000-8000-000000000001',state='a'.repeat(43);
const url=new URL('https://auth.mercadopago.com/authorization');
url.search=new URLSearchParams({state,redirect_uri:origin+MP_CALLBACK,response_type:'code',code_challenge_method:'S256',code_challenge:'b'.repeat(43)});
const data={environment:'sandbox',expires_in_seconds:600,authorization_url:url.href};
function storage(){const m=new Map();return {setItem:(k,v)=>m.set(k,v),getItem:k=>m.get(k),removeItem:k=>m.delete(k)}}
test('OAuth redirect stays on verified provider and stores no code or tokens',()=>{
 const s=storage();
 assert.equal(prepareMpRedirect(data,store,s,0),url.href);
 assert.deepEqual(JSON.parse(s.getItem(MP_PENDING_KEY)),{storeId:store,state,expiresAt:600000});
 for(const bad of ['https://evil.invalid/authorization',url.href+'&state=duplicate',url.href.replace('S256','plain')])assert.throws(()=>prepareMpRedirect({...data,authorization_url:bad},store,s,0));
 assert.throws(()=>prepareMpRedirect({...data,environment:'production'},store,s,0));
});
test('callback strips query and consumes state once in the same tab',()=>{
 const s=storage();prepareMpRedirect(data,store,s,0);
 const location=new URL(origin+MP_CALLBACK+'?code=secret-code&state='+state);
 let scrubbed=false;const history={replaceState:(_,__,path)=>{assert.equal(path,MP_CALLBACK);scrubbed=true}};
 assert.deepEqual(takeMpCallback(location,history,s,1),{storeId:store,code:'secret-code',state});
 assert.equal(scrubbed,true);assert.equal(s.getItem(MP_PENDING_KEY),undefined);
 assert.deepEqual(takeMpCallback(location,history,s,2),{error:true});
});
test('reject expired or foreign state and other hosts',()=>{
 const s=storage(),h={replaceState(){}};
 prepareMpRedirect(data,store,s,0);
 assert.deepEqual(takeMpCallback(new URL(origin+MP_CALLBACK+'?code=x&state='+state),h,s,600001),{error:true});
 prepareMpRedirect(data,store,s,0);
 assert.deepEqual(takeMpCallback(new URL(origin+MP_CALLBACK+'?code=x&state='+('b'.repeat(43))),h,s,1),{error:true});
 assert.equal(takeMpCallback(new URL('https://pitacco.com.br'+MP_CALLBACK),h,s,1),null);
});
test('pilot visibility requires explicit non-production backend status',()=>{
 const s={environment:'sandbox',payments_enabled:false,split_enabled:false,connected:false,configured:false};
 assert.equal(validMpStatus(s),true);assert.equal(validMpStatus({...s,payments_enabled:true}),false);assert.equal(validMpStatus({...s,environment:'production'}),false);
});

test('production callback can only originate from a production-specific start',()=>{
 const s=storage(),h={replaceState(){}},prod={...data,environment:'production'};
 assert.throws(()=>prepareMpRedirect(prod,store,s,0));
 assert.throws(()=>prepareMpRedirect(data,store,s,0,'production'));
 prepareMpRedirect(prod,store,s,0,'production');
 assert.deepEqual(takeMpCallback(new URL(origin+MP_CALLBACK+'?code=x&state='+state),h,s,1),{storeId:store,code:'x',state,environment:'production'});
 assert.equal(mpOAuthEndpoint('production'),'integration-mercado-pago-production-oauth');
 assert.equal(mpOAuthEndpoint(),'integration-mercado-pago-store-oauth');
 assert.throws(()=>mpOAuthEndpoint('unknown'));
 assert.equal(validMpStatus({environment:'production',payments_enabled:false,split_enabled:false,connected:true,configured:true},'production'),true);
});
