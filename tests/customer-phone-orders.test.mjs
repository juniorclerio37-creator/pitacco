import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';

const account=readFileSync(new URL('../marketing/conta.html',import.meta.url),'utf8');
const storefront=readFileSync(new URL('../marketing/cardapio.html',import.meta.url),'utf8');
const sql=readFileSync(new URL('../supabase/migrations/20261205214000_customer_verified_phone_and_merchant_delivery_codes.sql',import.meta.url),'utf8');
const board=readFileSync(new URL('../revisions/0.12/web/Pedidos.jsx',import.meta.url),'utf8');
const operations=readFileSync(new URL('../revisions/0.12/web/Operations.jsx',import.meta.url),'utf8');
const build=readFileSync(new URL('../scripts/build-cloudflare.sh',import.meta.url),'utf8');

test('phone/password login works without SMS, OTP or a paid messaging provider',()=>{
 assert.doesNotMatch(account,/signInWithOtp|verifyOtp|código por SMS|verificação por SMS/i);
 assert.doesNotMatch(sql,/auth\.users|phone_confirmed_at|OTP|SMS/i);
 assert.match(account,/p_password:pwd/);
 assert.match(account,/pitacco_customer_phone_access/);
 assert.match(sql,/extensions\.crypt\(pwd,extensions\.gen_salt\('bf',12\)\)/);
 assert.match(sql,/extensions\.crypt\(pwd,a\.password_hash\)/);
 assert.match(sql,/failed_count/);
 assert.match(sql,/locked_until/);
 assert.match(sql,/session_hash/);
 assert.match(sql,/to anon,authenticated;/);
});
test('registration requires order proof, not only a phone number',()=>{
 assert.match(sql,/p_tracking is not null/);
 assert.match(sql,/c\.tracking_token=p_tracking/);
 assert.match(sql,/c\.expires_at>now\(\)/);
 assert.match(sql,/pitacco_private\.customer_device_orders/);
 assert.match(sql,/ds\.revoked_at is null and ds\.expires_at>now\(\)/);
 assert.match(sql,/if not linked then/);
 assert.match(sql,/o\.store_id=sid and o\.source='proprio'/);
 assert.match(sql,/d\.status in \('atribuida','aceita','retirada'\)/);
});
test('existing device sees only its previously linked orders',()=>{
 assert.match(account,/pitacco_customer_device_orders/);
 assert.match(account,/pitacco_customer_device_session/);
 assert.match(account,/pitacco_customer_device_active_pins/);
 assert.match(sql,/pitacco_customer_device_active_pins/);
 assert.match(sql,/l\.device_hash=digest/);
 assert.match(storefront,/id="pitaccoAccountLink"/);
 assert.match(storefront,/\/conta\/\?loja=/);
 assert.match(build,/cp marketing\/conta\.html/);
});
test('merchant PIN is restricted to active own deliveries and store authorization',()=>{
 assert.match(sql,/public\.is_store_manager\(p_store\)/);
 assert.match(sql,/public\.pitacco_merchant_active_delivery_codes/);
 assert.match(board,/ownDeliveryCodes\[o\.id\]/);
 assert.match(operations,/ownDeliveryCodes\[o\.id\]/);
 assert.match(sql,/d\.logistics_provider='loja'/);
});
test('standalone account module syntax is valid',()=>{
 const script=account.match(/<script type="module">([\s\S]*?)<\/script>/)?.[1];
 assert.ok(script,'Module script was not found');
 const check=spawnSync(process.execPath,['--input-type=module','--check'],{input:script,encoding:'utf8'});
 assert.equal(check.status,0,check.stderr);
});
