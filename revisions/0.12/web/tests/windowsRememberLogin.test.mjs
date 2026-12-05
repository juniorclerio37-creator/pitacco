import test from 'node:test';
import assert from 'node:assert/strict';
import {windowsRememberLogin} from '../windowsRememberLogin.mjs';
const store=()=>{const m=new Map();return {getItem:k=>m.get(k)??null,setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)}};
for(const device of ['windows','android']){
 test(device+': session and refreshed token persist across restart regardless of remembered email',()=>{
  const s=store(),a=windowsRememberLogin(s,device);
  a.choose(true,'owner@example.invalid');a.storage.setItem('sb-session','first');
  const b=windowsRememberLogin(s,device);assert.equal(b.email,'owner@example.invalid');assert.equal(b.storage.getItem('sb-session'),'first');
  b.choose(false,'owner@example.invalid');b.storage.setItem('sb-session','rotated');
  const c=windowsRememberLogin(s,device);assert.equal(c.email,'');assert.equal(c.storage.getItem('sb-session'),'rotated');
  c.storage.removeItem('sb-session');assert.equal(windowsRememberLogin(s,device).storage.getItem('sb-session'),null);
  assert.equal(a.storage.getItem('sb-session'),null);
 });
}
test('legacy Windows preferences do not force repeated login',()=>{
 const s=store();s.setItem('pitacco-windows-remember-session','0');s.setItem('sb-session','valid');
 assert.equal(windowsRememberLogin(s).storage.getItem('sb-session'),'valid');
});
test('remembered email preferences are device-specific',()=>{
 const s=store();windowsRememberLogin(s).choose(true,'windows@example.invalid');
 windowsRememberLogin(s,'android').choose(true,'android@example.invalid');
 assert.equal(windowsRememberLogin(s).email,'windows@example.invalid');assert.equal(windowsRememberLogin(s,'android').email,'android@example.invalid');
});
