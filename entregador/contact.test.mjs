import test from 'node:test';
import assert from 'node:assert/strict';
import {resolveCustomerContact} from './contact.mjs';

test('real Brazilian phone opens WhatsApp with country code',()=>{
 const a=resolveCustomerContact({kind:'real',number:'(21) 98888-1234'});
 assert.equal(a.type,'real');
 assert.equal(a.href,'https://wa.me/5521988881234');
 assert.equal(a.localizer,null);
 const b=resolveCustomerContact({kind:'real',number:'+55 (21) 98888-1234'});
 assert.equal(b.href,a.href);
});
test('iFood intermediary 0800 calls phone and shows localizer, never WhatsApp',()=>{
 const result=resolveCustomerContact({kind:'intermediary',number:'0800 705 3040',localizer:'75159000'});
 assert.equal(result.type,'intermediary');
 assert.equal(result.href,'tel:08007053040,75159000');
 assert.equal(result.localizer,'75159000');
 assert.equal(result.href.includes('wa.me'),false);
});
test('0800 classified as intermediary even when labeled as real',()=>{
 const result=resolveCustomerContact({kind:'real',number:'0800 705 3040'});
 assert.equal(result.type,'intermediary');
 assert.ok(result.href.startsWith('tel:'));
});
test('missing, invalid, or masked contacts have no WhatsApp action',()=>{
 for(const data of [null,{}, {kind:'none',number:null},
   {kind:'unknown',number:'****1234'},{kind:'real',number:'12345'},
   {kind:'intermediary',number:'4004'}]){
  const result=resolveCustomerContact(data);
  assert.equal(result.href,null);
 }
});
test('expired marketplace contact is unavailable to call',()=>{
 const result=resolveCustomerContact({kind:'intermediary',number:'0800 705 3040',
   localizer:'75159000',expires_at:'2026-11-15T18:00:00Z'},Date.parse('2026-11-17T00:00:00Z'));
 assert.equal(result.type,'expired');
 assert.equal(result.href,null);
 assert.equal(result.localizer,null);
});
test('direct real number provided by a marketplace remains WhatsApp eligible',()=>{
 const result=resolveCustomerContact({kind:'real',number:'21988881234',localizer:null});
 assert.equal(result.type,'real');
 assert.equal(result.href,'https://wa.me/5521988881234');
});

test('0800 containing comma and labeled localizer is parsed into native dialer pause',()=>{
 const result=resolveCustomerContact({kind:'unknown',number:'0800 200 5011, localizador: 93898428'});
 assert.equal(result.type,'intermediary');
 assert.equal(result.number,'0800 200 5011');
 assert.equal(result.localizer,'93898428');
 assert.equal(result.href,'tel:08002005011,93898428');
 assert.equal(result.href.includes('wa.me'),false);
});
test('direct Brazilian customer phone opens prefilled native dialer',()=>{
 const c=resolveCustomerContact({kind:'real',number:'(21) 98888-1234'});
 assert.equal(c.callHref,'tel:+5521988881234');
});
test('iFood intermediary without localizer still opens native dialer to the 0800',()=>{
 const c=resolveCustomerContact({kind:'intermediary',number:'0800 200 5011'});
 assert.equal(c.href,'tel:08002005011');
 assert.equal(c.localizer,null);
});


test('99Food virtual mobile-format contact is visible and callable, not assumed WhatsApp-capable',()=>{
 const c=resolveCustomerContact({kind:'virtual',number:'(21) 98888-1234',localizer:'1234'});
 assert.equal(c.type,'virtual');
 assert.equal(c.number,'(21) 98888-1234');
 assert.equal(c.href,'tel:+5521988881234,1234');
 assert.equal(c.localizer,'1234');
 assert.equal(resolveCustomerContact({kind:'virtual',number:'***1234'}).href,null);
});
test('99Food virtual 0800 retains intermediary behavior',()=>{
 const c=resolveCustomerContact({kind:'virtual',number:'0800 200 5011',localizer:'1234'});
 assert.equal(c.type,'intermediary');
 assert.equal(c.href,'tel:08002005011,1234');
});
