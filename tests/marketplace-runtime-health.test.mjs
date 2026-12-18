import test from 'node:test';
import assert from 'node:assert/strict';
import {componentLabels,normalizeRuntimeHealth} from '../revisions/0.12/web/marketplaceRuntimeHealth.mjs';
test('monitor reports stale, missing or invalid units as not confirmed, not healthy',()=>{
 const now=Date.parse('2026-12-18T09:00:00Z');
 const payload={queried_at:'2026-12-18T09:00:00Z',queued_over_2m:2,review_or_uncertain:1,own_ready_unassigned:3,components:[
  {component:'intake',state:'scheduled',observed_at:'2026-12-18T08:59:00Z'},
  {component:'actions',state:'failed',observed_at:'2026-12-18T08:59:00Z'},
  {component:'finance',state:'scheduled',observed_at:'2026-12-18T08:50:00Z'},
  {component:'renewal',state:'invalid',observed_at:'2026-12-18T08:59:00Z'}
 ]};
 const result=normalizeRuntimeHealth(payload,now);assert.equal(result.components.length,Object.keys(componentLabels).length);
 const state=id=>result.components.find(c=>c.id===id).state;
 assert.equal(state('intake'),'scheduled');assert.equal(state('actions'),'failed');
 assert.equal(state('finance'),'not_confirmed');assert.equal(state('renewal'),'not_confirmed');assert.equal(state('manifest'),'not_confirmed');
 assert.equal(normalizeRuntimeHealth({...payload,queued_over_2m:null},now),null);
 assert.equal(normalizeRuntimeHealth(null,now),null);
});
