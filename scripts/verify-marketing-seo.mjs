import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const base='https://pitacco.com.br';
const local=path=>readFile(new URL('../web/dist'+path,import.meta.url),'utf8');
async function get(path){let error;for(let i=0;i<3;i++){try{const response=await fetch(base+path,{headers:{'Cache-Control':'no-cache'},signal:AbortSignal.timeout(15000)});assert.equal(response.status,200,path);return {body:await response.text(),type:response.headers.get('content-type')||''}}catch(e){error=e;if(i<2)await new Promise(r=>setTimeout(r,2000))}}throw error}
const sitemap=await get('/sitemap.xml');assert.match(sitemap.type,/xml/);assert.equal(sitemap.body,await local('/sitemap.xml'));
const robots=await get('/robots.txt');assert.match(robots.body,/Sitemap: https:\/\/pitacco\.com\.br\/sitemap.xml/);
for(const m of sitemap.body.matchAll(/<loc>https:\/\/pitacco\.com\.br([^<]+)<\/loc>/g)){
 const route=m[1],response=await get(route),expected=await local(route+'index.html');
 assert.match(response.type,/text\/html/);
 assert.ok(response.body.includes('rel="canonical" href="'+base+route+'"'),route+' canonical');
 assert.ok(response.body.includes(expected.match(/<title>[^<]+<\/title>/)[0]),route+' title');
 assert.ok(response.body.includes('/assets/marketing-brand.css'),route+' branding');
 console.log('PASS SEO public route '+route);
}
for(const route of ['/assets/marketing-brand.css','/assets/pitacco-mark.svg']){const response=await get(route);assert.equal(response.body,await local(route),route);}

const liveHome=await get('/');assert.ok(liveHome.body.includes('Até 3 contas de cada marketplace por estabelecimento'));assert.ok(liveHome.body.includes('pitacco-operacao.webp'));assert.ok(liveHome.body.includes('<h3>Pitacco Pedidos</h3>'));assert.ok(liveHome.body.includes('<h3>Pitacco Entregador</h3>'));assert.ok(liveHome.body.includes('<b>Mercado Pago</b>'));assert.ok(liveHome.body.includes('--brand:#b95414'));const photo=await fetch(base+'/assets/pitacco-operacao.webp',{signal:AbortSignal.timeout(15000)});assert.equal(photo.status,200);assert.match(photo.headers.get('content-type')||'',/image\/webp/);assert.deepEqual(Buffer.from(await photo.arrayBuffer()),await readFile(new URL('../web/dist/assets/pitacco-operacao.webp',import.meta.url)));
