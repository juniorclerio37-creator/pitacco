import test from 'node:test';
import assert from 'node:assert/strict';
import {windowsRememberLogin} from '../windowsRememberLogin.mjs';
const store=()=>{const m=new Map();return {getItem:k=>m.get(k)??null,setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)}};
test('remembered SDK session and email survive restart, sign out clears session',()=>{const s=store(), a=windowsRememberLogin(s);a.choose(true,'owner@example.invalid');a.storage.setItem('sb-session','session');const b=windowsRememberLogin(s);assert.equal(b.email,'owner@example.invalid');assert.equal(b.storage.getItem('sb-session'),'session');b.storage.removeItem('sb-session');assert.equal(windowsRememberLogin(s).storage.getItem('sb-session'),null)});
test('unchecked login retains token only in memory and forgets the email',()=>{const s=store(),a=windowsRememberLogin(s);a.choose(true,'owner@example.invalid');a.storage.setItem('sb-session','old');a.choose(false,'owner@example.invalid');a.storage.setItem('sb-session','new');assert.equal(a.storage.getItem('sb-session'),'new');assert.equal(s.getItem('sb-session'),null);const b=windowsRememberLogin(s);assert.equal(b.email,'');assert.equal(b.storage.getItem('sb-session'),null)});
