import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium} from '../web/node_modules/playwright/index.mjs';
const html=await readFile(new URL('../web/dist/index.html',import.meta.url),'utf8');
const systemHtml=await readFile(new URL('../web/dist/sistema/index.html',import.meta.url),'utf8');
const asset=path=>readFile(new URL('../web/dist'+path,import.meta.url),'utf8');
const solutionPaths=['cardapio-digital','gestao-de-pedidos','gestao-de-entregas','sistema-para-acaiteria','sistema-para-hamburgueria','sistema-para-pizzaria','delivery-sem-mensalidade'].map(x=>'/solucoes/'+x+'/');
const staticPages=new Map(await Promise.all([...solutionPaths,'/privacidade/','/termos/'].map(async path=>[path,await asset(path+'index.html')])));
const offerDisplay=await asset('/assets/public-plan-display.mjs');
const css=await asset('/assets/marketing-brand.css'),mark=await asset('/assets/pitacco-mark.svg');
const browser=await chromium.launch({headless:true});
try{
 for(const width of [320,390,510,640,768,900,1024,1440]){
  const page=await browser.newPage({viewport:{width,height:900},reducedMotion:'reduce'});
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  // Exercise the real module with a deterministic same-origin SDK fixture.
  // No access to the live offer or production credentials during CI.
  await page.route('https://landing.fixture.invalid/**',async route=>{
   const path=new URL(route.request().url()).pathname;
   if(path==='/assets/public-plan-display.mjs')return route.fulfill({contentType:'text/javascript',body:offerDisplay});
   if(path==='/assets/marketing-brand.css')return route.fulfill({contentType:'text/css',body:css});
   if(path==='/assets/pitacco-mark.svg')return route.fulfill({contentType:'image/svg+xml',body:mark});
   if(staticPages.has(path))return route.fulfill({contentType:'text/html',body:staticPages.get(path)});
   if(path==='/sistema/')return route.fulfill({contentType:'text/html',body:systemHtml});
   if(path==='/')return route.fulfill({contentType:'text/html',body:html});
   if(path==='/assets/menu-supabase.mjs')return route.fulfill({contentType:'text/javascript',body:"export function createClient(){return {rpc:async()=>({data:{terms_version:'fixture',plans:[{code:'free',commission_basis_points:200,available:true},{code:'complete',monthly_cents:5990,trial_days:15,available:true}]},error:null})}};"});
   return route.fulfill({status:404,body:''});
  });
  await page.goto('https://landing.fixture.invalid/',{waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.querySelector('[data-flex-rate]')?.textContent==='2%');
  assert.equal(await page.locator('.demo-choice').count(),6);
  assert.equal(await page.locator('.partner-logo').count(),3);
  assert.equal(await page.locator('.partner-logo img[src^="https:"]').count(),0,'production logos must not fetch external URLs');
  const overflow=await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+1);
  if(overflow){const offenders=await page.evaluate(()=>[...document.querySelectorAll('body *')].filter(e=>{const r=e.getBoundingClientRect();return r.width>0&&r.right>innerWidth+1}).slice(0,12).map(e=>({tag:e.tagName,class:String(e.className),right:e.getBoundingClientRect().right,text:e.textContent.slice(0,65)})));console.error('Overflow elements',width,offenders)}
  assert.equal(overflow,false,'page horizontal overflow at '+width);
  const headerOverflow=await page.locator('.nav').evaluate(el=>el.scrollWidth>el.clientWidth+1);
  assert.equal(headerOverflow,false,'header overflow at '+width);
  for(const view of ['vendas','pedidos','entregas','cardapio','fideliza','financeiro']){
   await page.locator('.demo-choice[data-view="'+view+'"]').click();
   assert.equal(await page.locator('[data-panel]:visible').count(),1);
   assert.equal(await page.locator('[data-panel="'+view+'"]').isVisible(),true);
   const overflowing=await page.locator('[data-panel="'+view+'"] .kpi').evaluateAll(els=>els.filter(e=>e.scrollWidth>e.clientWidth+1).map(e=>e.textContent));
   assert.deepEqual(overflowing,[],'KPI overflow at '+width+' '+view);
   assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+1),false,'panel overflow at '+width+' '+view);
  }
  await page.locator('[data-demo-link="fideliza"]').click();
  assert.equal(await page.locator('[data-panel="fideliza"]').isVisible(),true);
  if(width<=1040){await page.locator('.menu-toggle').click();assert.equal(await page.locator('#siteMenu').isVisible(),true);await page.keyboard.press('Escape');assert.equal(await page.locator('#siteMenu').isVisible(),false)}
  await page.locator('#sales').evaluate(e=>{e.value='2000';e.dispatchEvent(new Event('input',{bubbles:true}))});
  assert.match(await page.locator('#flexCost').textContent(),/40,00/);
  assert.match(await page.locator('#calcHint').textContent(),/Flex.*19,90/);
  assert.equal(errors.length,0,errors.join('\n'));
  await page.goto('https://landing.fixture.invalid/sistema/',{waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.querySelector('[data-fixed-price]')?.textContent.includes('59,90'));
  assert.equal(await page.locator('[data-group]:visible').count(),17);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+1),false,'system page overflow '+width);
  await page.locator('[data-filter="fidelidade"]').click();
  assert.equal(await page.locator('[data-group]:visible').count(),3);
  await page.locator('#featureSearch').fill('cashback');
  assert.equal(await page.locator('[data-group]:visible').count(),1);
  await page.locator('#featureSearch').fill('zzzz-no-result');
  assert.equal(await page.locator('#emptyResult').isVisible(),true);
  await page.locator('#clearFilters').click();
  assert.equal(await page.locator('[data-group]:visible').count(),17);
  await page.locator('#featureSearch').fill('impressao');
  assert.ok(await page.locator('#windows').isVisible(),'accent-insensitive search');
  if(width<=800){await page.locator('.menu-toggle').click();assert.equal(await page.locator('#siteMenu').isVisible(),true);await page.keyboard.press('Escape');assert.equal(await page.locator('#siteMenu').isVisible(),false)}
  assert.equal(errors.length,0,errors.join('\n'));
  for(const route of [...solutionPaths,'/privacidade/','/termos/']){
   await page.goto('https://landing.fixture.invalid'+route,{waitUntil:'load'});
   if(route.startsWith('/solucoes/'))await page.waitForFunction(()=>document.querySelector('[data-fixed-price]')?.textContent.includes('59,90'));
   assert.equal(await page.evaluate(()=>getComputedStyle(document.documentElement).getPropertyValue('--brand').trim()),'#c91d3d',route);
   assert.ok(await page.locator('header .pitacco-mark').evaluate(e=>e.complete&&e.naturalWidth>0),'brand mark '+route);
   assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+1),false,'marketing page overflow '+route+' at '+width);
  }
  await page.close();
  console.log('PASS landing mobile/desktop interactions and dimensions: '+width+'px');
 }
}finally{await browser.close()}
