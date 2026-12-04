import {test} from 'node:test';
import assert from 'node:assert/strict';
import {previewQuotes} from '../revisions/0.12/web/partner-quote-preview.mjs';
const t=1775000000000,id=n=>'ca100000-0000-0000-0000-'+String(n).padStart(12,'0');
const a={quoteId:id(1),provider:'lalamove',vehicle:'moto',currency:'BRL',feeCents:950,durationMinutes:null,distanceMeters:4500,expiresAt:t+60000,secret:'private'};
const b={...a,quoteId:id(2),provider:'uber-direct',vehicle:'moto',feeCents:1200,durationMinutes:12,distanceMeters:2500};
const result=quotes=>({available:true,operational:false,quotes});
test('compare verified registered quotes by price, ETA and vehicle without leaking extra fields',()=>{
 assert.deepEqual(previewQuotes(result([b,a]),t).map(q=>q.quoteId),[id(1),id(2)]);
 assert.deepEqual(previewQuotes(result([a,b]),t,'all','duration').map(q=>q.quoteId),[id(2),id(1)]);
 assert.deepEqual(previewQuotes(result([a,b]),t,'bike').map(q=>q.quoteId),[id(2)]);
 assert.ok(!JSON.stringify(previewQuotes(result([a]),t)).includes('private'));
});
test('expired, invalid modal, duplicate and unavailable quotes cannot be selected',()=>{
 assert.deepEqual(previewQuotes(result([a]),t+60000),[]);
 assert.deepEqual(previewQuotes(result([{...b,provider:'lalamove',vehicle:'bike',distanceMeters:3001}]),t),[]);
 assert.deepEqual(previewQuotes(result([a,{...a,quoteId:id(3)}]),t),[]);
 assert.deepEqual(previewQuotes({...result([a]),available:false},t),[]);
 assert.deepEqual(previewQuotes({...result([a]),operational:true},t),[]);
});

test('own-fleet highlight does not hide valid external quotations',()=>{
 assert.deepEqual(previewQuotes({...result([a,b]),ownPriority:true},t).map(q=>q.quoteId),[id(1),id(2)]);
});

test('Lalamove modal filter never hides other providers',()=>{
 assert.deepEqual(previewQuotes(result([a,b]),t,'moto').map(q=>q.quoteId),[id(1),id(2)]);
 assert.deepEqual(previewQuotes(result([{...b,vehicle:'bike'}]),t),[]);
});
