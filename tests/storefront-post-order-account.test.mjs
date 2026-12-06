import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {runInNewContext} from 'node:vm';

const storefront=readFileSync(new URL('../marketing/cardapio.html',import.meta.url),'utf8');
const account=readFileSync(new URL('../marketing/conta.html',import.meta.url),'utf8');
const migration=readFileSync(new URL('../supabase/migrations/20261205214000_customer_verified_phone_and_merchant_delivery_codes.sql',import.meta.url),'utf8');

test('signup only follows confirmed checkout and never gates tracking',()=>{
 const created=storefront.indexOf("if(!data?.order_id)throw");
 const success=storefront.indexOf("showPostOrderAccountInvite(data)");
 const tracking=storefront.indexOf("Acompanhar meu pedido",created);
 assert.ok(created>=0&&success>created&&tracking>created);
 assert.match(storefront,/if\(!v2Only\(\)\|\|pagbankPreviewMode\|\|studioPreviewActive\|\|!order\?\.tracking_token\)return/);
 assert.match(storefront,/Agora não — acompanhar meu pedido/);
 assert.match(storefront,/skip\.onclick=\(\)=>invite\.remove\(\)/);
});
test('post order registration uses order proof, password, no SMS, and existing phone',()=>{
 assert.match(storefront,/const phone=loyaltyPhoneDigits\(pendingRequest\?\.p_phone\|\|\$\('phone'\)\.value\)/);
 assert.match(storefront,/p_action:'register'/);
 assert.match(storefront,/p_tracking:order\.tracking_token/);
 assert.match(storefront,/password\.value!==confirmation\.value/);
 assert.doesNotMatch(storefront.slice(storefront.indexOf('function showPostOrderAccountInvite'),storefront.indexOf('// V2 checkout: same order engine')),/signInWithOtp|verifyOtp/);
 assert.match(migration,/p_tracking is not null/);
 assert.match(migration,/extensions\.crypt/);
});
test('merchant identity and benefits are driven by current store settings',()=>{
 assert.match(storefront,/#success \.post-order-signup/);
 assert.match(storefront,/var\(--brand\)/);
 assert.match(storefront,/var\(--on-brand\)/);
 assert.match(storefront,/loyaltyProgram\?\.rules/);
 assert.match(storefront,/rules\.cashback_enabled/);
 assert.match(storefront,/rules\.referrals_enabled/);
 assert.match(account,/shop\.appearance/);
 assert.match(account,/pitacco_loyalty_program/);
 assert.match(account,/accountStoreLogo/);
 assert.match(account,/get_public_menu/);
});
test('storefront scripts parse successfully',()=>{
 for(const source of [storefront,account]){
  const script=source.match(/<script type="module">([\s\S]*?)<\/script>/)?.[1];
  assert.ok(script,'Expected standalone module');
  const res=spawnSync(process.execPath,['--input-type=module','--check'],{input:script,encoding:'utf8'});
  assert.equal(res.status,0,res.stderr);
 }
});

test('commercial Pix offers optional signup only after paid order with matching original phone',()=>{
 const start=storefront.indexOf('function commercialPixFinish(m,data){');
 const end=storefront.indexOf('async function commercialPixConsult',start);
 assert.ok(start>=0&&end>start);
 const source=storefront.slice(start,end);
 const order={order_id:'order-1',tracking_token:'fixture-tracking',payment_status:'paid'};
 const pending={p_request:'request-1',p_payment:'pix_mercado_pago',p_phone:'21999999999'};
 function run({complete=true,clear=true,request=pending,tracking=true,throwInvite=false}={}){
  const events=[],nodes=new Map();
  const $=id=>{if(!nodes.has(id))nodes.set(id,{append(){events.push('tracking')},replaceChildren(){events.push('success')}});return nodes.get(id)};
  const ctx={commercialPixSession:{checkoutId:'request-1'},pendingRequest:request,cartRecoveryId:'request-1',completed:false,submitting:true,referralCode:'',referralStorageKey:'ref',localStorage:{removeItem(){}},rememberConfirmedOrder:async()=>{},persistCartDraft(){},$,el:()=>({}),money:String,loyaltyPhoneDigits:s=>s.replace(/[^0-9]/g,''),showPostOrderAccountInvite(o){assert.equal(o.order_id,'order-1');events.push('invite');if(throwInvite)throw Error('optional UI failed')},m:{pixViewState:()=>({complete}),clearCompletedPixSession:()=>clear},data:{order:tracking?order:{...order,tracking_token:null},amount_cents:100}};
  runInNewContext(source+String.fromCharCode(10)+'commercialPixFinish(m,data)',ctx);
  return {events,completed:ctx.completed};
 }
 assert.deepEqual(run().events,['success','tracking','invite']);
 assert.deepEqual(run({throwInvite:true}).events,['success','tracking','invite']);
 assert.deepEqual(run({complete:false}).events,[]);
 assert.deepEqual(run({clear:false}).events,[]);
 assert.deepEqual(run({request:null}).events,['success','tracking']);
 assert.deepEqual(run({request:{...pending,p_request:'other'}}).events,['success','tracking']);
 assert.deepEqual(run({request:{...pending,p_phone:''}}).events,['success','tracking']);
 assert.deepEqual(run({tracking:false}).events,['success']);
 assert.equal(run({throwInvite:true}).completed,true);
});
