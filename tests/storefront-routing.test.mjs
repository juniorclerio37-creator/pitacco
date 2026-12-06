import test from 'node:test';
import assert from 'node:assert/strict';
import worker from '../cloudflare/storefront.mjs';
import {storefrontLink} from '../revisions/0.12/web/storefrontLink.mjs';

function assetPath(url, method='GET'){
 return worker.fetch(new Request(url,{method}),{ASSETS:{fetch:request=>{
  const u=new URL(request.url),value=u.pathname+u.search;
  return u.hostname==='app.pitacco.com.br'&&['/','/app','/app/','/app/index.html'].includes(u.pathname)
   ?new Response(value,{headers:{'Content-Type':'text/html'}}):value;
 }} });
}

test('store slugs are served at the public domain without redirecting the browser',()=>{
 assert.equal(assetPath('https://pitacco.com.br/acaidolinho'),'/cardapio/');
 assert.equal(assetPath('https://www.pitacco.com.br/loja-dois/?utm_source=qr','HEAD'),'/cardapio/?utm_source=qr');
 assert.equal(storefrontLink('acaidolinho'),'https://pitacco.com.br/acaidolinho');
 assert.equal(storefrontLink('loja-dois','https://homologacao.pitacco.test/'),'https://homologacao.pitacco.test/loja-dois');
 assert.equal(storefrontLink('../admin'),'');
});

test('marketing, legacy menu, assets and the application keep their existing routes',async()=>{
 for(const path of ['/', '/cadastro/', '/baixar-pedidos', '/baixar-pedidos/', '/assets/app-releases-public.mjs', '/produtos', '/cardapio/?loja=acaidolinho', '/assets/file.js','/acompanhar/?token=fixture']){
  assert.equal(assetPath('https://pitacco.com.br'+path),path);
 }
 assert.equal(await (await assetPath('https://app.pitacco.com.br/app/?aba=Produtos')).text(),'/app/?aba=Produtos');
 assert.equal(assetPath('https://app.pitacco.com.br/acaidolinho'),'/acaidolinho');
 assert.equal(assetPath('https://pitacco.com.br/acaidolinho','POST'),'/acaidolinho');
});

test('merchant entry always requests current HTML while hashed assets retain cache policy',async()=>{
 const env={ASSETS:{fetch:request=>{
  const path=new URL(request.url).pathname;
  if(path.startsWith('/assets/'))return new Response('bundle',{headers:{'Cache-Control':'public,max-age=31536000,immutable','Content-Type':'application/javascript'}});
  assert.equal(request.headers.has('if-none-match'),false);
  assert.equal(request.headers.has('if-modified-since'),false);
  return new Response('<html>new release</html>',{headers:{'Content-Type':'text/html','Cache-Control':'public,max-age=86400'}});
 }}};
 for(const path of ['/','/app','/app/','/app/index.html']){
  const response=await worker.fetch(new Request('https://app.pitacco.com.br'+path+'?aba=Aparencia',{headers:{'If-None-Match':'"old"','If-Modified-Since':'Wed, 21 Oct 2015 07:28:00 GMT'}}),env);
  assert.equal(response.headers.get('cache-control'),'no-cache, no-store, must-revalidate');
  assert.equal(await response.text(),'<html>new release</html>');
 }
 const asset=await worker.fetch(new Request('https://app.pitacco.com.br/assets/index-abc.js'),env);
 assert.equal(asset.headers.get('cache-control'),'public,max-age=31536000,immutable');
});

test('former Windows download URL redirects to corrected Pedidos page',()=>{
 const response=assetPath('https://pitacco.com.br/baixar-windows/');
 assert.equal(response.status,302);
 assert.equal(response.headers.get('location'),'https://pitacco.com.br/baixar-pedidos/');
});

test('commercial Pix public route stays closed without configuration',async()=>{
 const r=await worker.fetch(new Request('https://pitacco.com.br/api/checkout/mercado-pago',{method:'POST',headers:{origin:'https://pitacco.com.br','content-type':'application/json'},body:'{}'}),{});
 assert.equal(r.status,503);assert.equal(r.headers.get('cache-control'),'no-store');
});
test('commercial Pix gateway limits requests and forwards only to the fixed backend',async()=>{
 const {handleCommercialPixCheckout}=await import('../cloudflare/commercial-pix-checkout.mjs');
 const key='k'.repeat(43);let forwarded=0,limit=true,createLimit=true;
 const env={PITACCO_MP_COMMERCIAL_CHECKOUT_RELAY_ENABLED:'true',PITACCO_MP_COMMERCIAL_PIX_ENABLED:'true',PITACCO_MP_COMMERCIAL_CHECKOUT_RELAY_KEY:key,MP_CHECKOUT_LIMIT:{limit:async()=>({success:limit})},MP_CREATE_LIMIT:{limit:async()=>({success:createLimit})}};
 const input={action:'status',slug:'fixture-store',checkoutId:'00000000-0000-4000-8000-000000000001',capability:'a'.repeat(64)};
 const req=(data=input,origin='https://pitacco.com.br')=>new Request('https://pitacco.com.br/api/checkout/mercado-pago',{method:'POST',headers:{origin,'cf-connecting-ip':'192.0.2.1','content-type':'application/json','x-pitacco-checkout-relay-key':'attacker','user-agent':'untrusted-client'},body:JSON.stringify(data)});
 const fetcher=async(url,o)=>{forwarded++;assert.equal(url,'https://api.pitacco.com.br/functions/v1/integration-mercado-pago-commercial-checkout');assert.equal(o.headers['x-pitacco-checkout-relay-key'],key);assert.equal(o.headers['user-agent'],'Pitacco-Webhook/1.0');assert.equal(o.redirect,'manual');return Response.json({finalization_state:'waiting'})};
 assert.equal((await handleCommercialPixCheckout(req(input,'https://other.invalid'),env,fetcher)).status,403);
 limit=false;assert.equal((await handleCommercialPixCheckout(req(),env,fetcher)).status,429);limit=true;
 assert.equal((await handleCommercialPixCheckout(req({...input,action:'create'}),{...env,PITACCO_MP_COMMERCIAL_PIX_ENABLED:'false'},fetcher)).status,503);
 createLimit=false;assert.equal((await handleCommercialPixCheckout(req({...input,action:'create'}),env,fetcher)).status,429);
 assert.equal(forwarded,0);
 assert.equal((await handleCommercialPixCheckout(req(),env,fetcher)).status,200);assert.equal(forwarded,1);
 assert.equal((await handleCommercialPixCheckout(req(),env,async()=>new Response(null,{status:302,headers:{location:'https://other.invalid'}}))).status,503);
});
