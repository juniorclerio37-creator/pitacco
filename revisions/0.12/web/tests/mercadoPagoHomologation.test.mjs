import test from 'node:test';
import assert from 'node:assert/strict';
import {mpHomologationEvidence} from '../mercadoPagoHomologation.mjs';
test('only actual verified sandbox evidence advances the checklist',()=>{
 const rows=mpHomologationEvidence({vault:{environment:'sandbox',configured:true,revision:1},webhook:{payment_confirmation:false,recent:[{state:'signature_verified',received_at:'2026-12-05T10:00:00Z'}]},oauth:{environment:'sandbox',configured:true,connected:true,payments_enabled:false,split_enabled:false}});
 assert.deepEqual(rows.filter(r=>r.state==='verified').map(r=>r.id),['credentials','webhook','oauth']);
 assert.equal(rows.filter(r=>r.state==='not-implemented').length,7);
});
test('missing, production, or inconsistent evidence never approves a step',()=>{
 const rows=mpHomologationEvidence({vault:{environment:'production',configured:true,revision:1},webhook:{payment_confirmation:true,recent:[{state:'signature_verified',received_at:'2026-12-05T10:00:00Z'}]},oauth:{environment:'sandbox',configured:true,connected:true,payments_enabled:true,split_enabled:false}});
 assert.equal(rows.filter(r=>r.state==='verified').length,0);
 assert.equal(mpHomologationEvidence().filter(r=>r.state==='unknown').length,3);
});
