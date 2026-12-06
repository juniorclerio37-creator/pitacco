import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';

const account=readFileSync(new URL('../marketing/conta.html',import.meta.url),'utf8');
const storefront=readFileSync(new URL('../marketing/cardapio.html',import.meta.url),'utf8');
const sql=readFileSync(new URL('../supabase/migrations/20261205214000_customer_verified_phone_and_merchant_delivery_codes.sql',import.meta.url),'utf8');
const exception=readFileSync(new URL('../supabase/migrations/20261205213000_own_courier_delivery_without_code.sql',import.meta.url),'utf8');
const board=readFileSync(new URL('../revisions/0.12/web/Pedidos.jsx',import.meta.url),'utf8');
const operations=readFileSync(new URL('../revisions/0.12/web/Operations.jsx',import.meta.url),'utf8');
const build=readFileSync(new URL('../scripts/build-cloudflare.sh',import.meta.url),'utf8');

test('SMS login needs actual server verification before reading sensitive orders',()=>{
 assert.match(account,/auth\.signInWithOtp\(/);
 assert.match(account,/auth\.verifyOtp\(\{phone:requestedPhone,token,type:'sms'\}\)/);
 assert.match(account,/pitacco_customer_verified_phone_orders/);
 assert.match(sql,/u\.phone_confirmed_at is not null/);
 assert.match(sql,/auth\.users/);
 assert.match(sql,/auth\.uid\(\)/);
 assert.match(sql,/o\.store_id=sid/);
 assert.match(sql,/o\.source='proprio'/);
 assert.match(sql,/from public,anon,authenticated/);
 assert.match(sql,/to authenticated;/);
 assert.doesNotMatch(sql,/to anon,authenticated;/);
});
test('customer sees a PIN only on an active own-store delivery',()=>{
 assert.match(sql,/d\.status in \('atribuida','aceita','retirada'\)/);
 assert.match(sql,/d\.logistics_provider='loja'/);
 assert.match(account,/order-pin/);
 assert.match(account,/o\.delivery_code/);
 assert.match(account,/Acompanhar pedido/);
 assert.match(storefront,/id="pitaccoAccountLink"/);
 assert.match(storefront,/\/conta\/\?loja=/);
 assert.match(build,/cp marketing\/conta\.html/);
});
test('merchant-only delivery code is available on cards, never handed to the courier',()=>{
 assert.match(sql,/public\.is_store_manager\(p_store\)/);
 assert.match(sql,/public\.pitacco_merchant_active_delivery_codes/);
 assert.match(board,/ownDeliveryCodes\[o\.id\]/);
 assert.match(operations,/ownDeliveryCodes\[o\.id\]/);
 assert.match(exception,/courier_delivery_completed_without_code/);
 assert.match(exception,/pin_verified',false/);
 assert.doesNotMatch(exception,/set delivery_code_verified_at/);
});
test('standalone account module syntax is valid',()=>{
 const script=account.match(/<script type="module">([\s\S]*?)<\/script>/)?.[1];
 assert.ok(script,'Module script was not found');
 const check=spawnSync(process.execPath,['--input-type=module','--check'],{input:script,encoding:'utf8'});
 assert.equal(check.status,0,check.stderr);
});
