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


// Structural regression guard: the payment card must reuse the official OAuth
// flow, never reintroduce a merchant token form or pilot charge.
test('payment methods use the direct OAuth card without redundant consent or pilot form',async()=>{
 const {readFile}=await import('node:fs/promises');
 const settings=await readFile(new URL('../revisions/0.12/web/StorefrontSettings.jsx',import.meta.url),'utf8');
 const component=await readFile(new URL('../revisions/0.12/web/MerchantMercadoPagoSetup.jsx',import.meta.url),'utf8');
 assert.match(settings,/mp-provider-card/);
 assert.match(settings,/environment="production" showPilot=\{false\}/);
 assert.match(settings,/filter\(\(\[id\]\)=>id!=='mercado_pago'\)/);
 assert.doesNotMatch(component,/window\.confirm\(/);
 assert.doesNotMatch(component,/Autorizo a vinculação/);
 assert.match(component,/prepareMpRedirect\(r\.data,storeId,window\.sessionStorage,Date\.now\(\),environment\)/);
 assert.match(component,/window\.location\.assign\(target\)/);
 assert.match(component,/production&&showPilot&&status\?\.connected===true&&<MerchantMercadoPagoPixPilot/);
 assert.match(component,/p_accept:accept/);
 assert.match(component,/<strong>Pix automático<\/strong><\/span>/);
});

test('connected payment card stays compact and retains consent and exception handling',async()=>{
 const {readFile}=await import('node:fs/promises');
 const component=await readFile(new URL('../revisions/0.12/web/MerchantMercadoPagoSetup.jsx',import.meta.url),'utf8');
 const connected=component.slice(component.indexOf('if(production&&!showPilot&&status?.connected===true)return'),component.indexOf('if(production&&!showPilot)return'));
 assert.match(connected,/Pix automático/);
 assert.match(connected,/role="switch" aria-label="Pix automático"/);
 assert.match(connected,/checked=\{pixEnabled\}/);
 assert.doesNotMatch(connected,/Recebimentos e estornos automáticos|mp-pix-availability|Ativar Pix com devolução automática/);
 assert.doesNotMatch(connected,/Ao ativar o Pix|Devoluções de pedidos cancelados|Atualizar devoluções|cancelledRows\.map|reviewRows\?\.map|Conta conectada/);
 assert.match(connected,/Há pagamentos que precisam de conferência/);
 assert.match(component,/pitacco_mp_commercial_store_enable_with_refunds/);
 assert.match(component,/refund_authorized!==true/);
 assert.match(component,/x\?\.payment_status==='charged_back'\|\|\(x\?\.payment_status==='approved'&&!\['queued','processing'\]\.includes\(x\.refund_state\)\)/);
});
