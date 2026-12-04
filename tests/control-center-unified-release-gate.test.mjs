import {test} from 'node:test';
import assert from 'node:assert/strict';
import {verifyUnifiedRelease,requiredWorkflows,requiredArtifacts} from '../scripts/verify-unified-release.mjs';
const sha='a'.repeat(40);
function evidence(){
 const runs=requiredWorkflows.map((path,i)=>({id:i+1,path,head_sha:sha,head_branch:'work/integration-hub',event:'push',status:'completed',conclusion:'success'}));
 const artifacts=runs.flatMap(r=>(requiredArtifacts[r.path]||[]).map(name=>({name,expired:false,size_in_bytes:100,workflow_run:{id:r.id,head_sha:sha}})));
 return {sha,runs,artifacts};
}
test('all builds must belong to the same revision; even green CI does not approve production',()=>{
 const e=evidence(),r=verifyUnifiedRelease(e);assert.equal(r.technicalEvidenceComplete,true);assert.equal(r.productionApproved,false);
 e.artifacts[0].workflow_run.head_sha='b'.repeat(40);assert.equal(verifyUnifiedRelease(e).technicalEvidenceComplete,false);
});
test('failed rerun, missing signed artifact and expired artifact block release',()=>{
 const e=evidence();e.runs.push({...e.runs[0],id:99,conclusion:'failure'});assert.equal(verifyUnifiedRelease(e).technicalEvidenceComplete,false);
 const x=evidence();x.artifacts[1].expired=true;assert.equal(verifyUnifiedRelease(x).technicalEvidenceComplete,false);
 const y=evidence();y.artifacts.pop();assert.equal(verifyUnifiedRelease(y).technicalEvidenceComplete,false);
});
