import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {validatePublicKey,rewritePublicConfig,productionKey} from '../scripts/configure-vps-release.mjs';
const jwt=role=>'eyJhbGciOiJIUzI1NiJ9.'+Buffer.from(JSON.stringify({role})).toString('base64url')+'.signature';
test('VPS release replaces legacy endpoint and public key, rejects privileged credentials',()=>{
 const key=jwt('anon');
 assert.equal(validatePublicKey(key),key);
 assert.throws(()=>validatePublicKey(jwt('service_role')));
 assert.throws(()=>validatePublicKey(''));
 assert.throws(()=>validatePublicKey('sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj'));
 const out=rewritePublicConfig('https://mdevzehqcpcgxspwbiyz.supabase.co sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj',key);
 assert.equal(out,'https://api.pitacco.com.br '+key);
});
test('new store publication preserves existing store preferences and slug uniqueness',()=>{
 const sql=readFileSync(new URL('../docs/sql/auto-publish-new-stores.sql',import.meta.url),'utf8');
 assert.match(sql,/ALTER COLUMN enabled SET DEFAULT true/);
 assert.match(sql,/values \(p_store,candidate,true\)/);
 assert.match(sql,/pitacco_owner_copy_catalog/);
 assert.match(sql,/pitacco_provision_storefront/);
 assert.doesNotMatch(sql,/UPDATE public.public_menu_settings SET enabled\s*=\s*true/i);
});
test('landing signup uses local SDK, preserves selected plan and requires confirmed store',()=>{
 const html=readFileSync(new URL('../marketing/cadastro.html',import.meta.url),'utf8');
 assert.match(html,/from '\/assets\/menu-supabase\.mjs'/);
 assert.match(html,/pitacco_register_store_plan/);
 assert.match(html,/if\(!registered\?\.store_id\)throw Error/);
 assert.match(html,/emailRedirectTo:location.origin\+'\/cadastro\//);
});

test('production release has an explicit public VPS configuration and rejects invalid overrides',()=>{
 const cfg=JSON.parse(readFileSync(new URL('../config/vps-public.json',import.meta.url),'utf8'));
 assert.equal(cfg.endpoint,'https://api.pitacco.com.br');
 assert.equal(productionKey(''),cfg.publishableKey);
 assert.throws(()=>productionKey(jwt('service_role')));
});

test('signup waits for email verification and requires an explicit login after the callback',()=>{const html=readFileSync(new URL('../marketing/cadastro.html',import.meta.url),'utf8');assert.match(html,/id="confirmation"/);assert.match(html,/Confira seu e-mail/);assert.match(html,/showConfirmation\(\)/);assert.match(html,/email_confirmed_at/);assert.match(html,/signOut\(\{scope:'local'\}\)/);assert.match(html,/showLogin\(true\)/);assert.match(html,/auth\.resend/);assert.doesNotMatch(html,/if\(data\.session\)\{await registerStore/);});
