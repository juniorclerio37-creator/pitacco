// Read-only gate for the one coordinated release. No GitHub/production mutations.
export const requiredWorkflows=Object.freeze(['.github/workflows/unified-return-validation.yml','.github/workflows/windows.yml','.github/workflows/pedidos-apk.yml','.github/workflows/courier-apk.yml','.github/workflows/entregador-tests.yml']);
export const requiredArtifacts=Object.freeze({
 '.github/workflows/unified-return-validation.yml':['Pitacco-Web-Control-Center-validado'],
 '.github/workflows/windows.yml':['Pitacco-Windows-x64'],
 '.github/workflows/pedidos-apk.yml':['Pitacco-Pedidos-1.0.1-assinado-homologacao'],
 '.github/workflows/courier-apk.yml':['Pitacco-Entregador-Android-estavel']
});
export function verifyUnifiedRelease({sha,runs,artifacts}={}){
 if(!/^[0-9a-f]{40}$/.test(sha||'')||!Array.isArray(runs)||!Array.isArray(artifacts))throw Error('invalid_evidence');
 const blockers=[];
 for(const path of requiredWorkflows){
  const matches=runs.filter(r=>r.path===path&&r.head_sha===sha&&r.head_branch==='work/integration-hub'&&['push','workflow_dispatch'].includes(r.event)).sort((a,b)=>Number(b.id)-Number(a.id));
  const run=matches[0];
  if(!run||run.status!=='completed'||run.conclusion!=='success'){blockers.push({path,reason:'validation_missing_or_failed'});continue}
  for(const name of requiredArtifacts[path]||[]){
   const found=artifacts.filter(a=>a.name===name&&a.expired===false&&a.size_in_bytes>0&&a.workflow_run?.id===run.id&&a.workflow_run?.head_sha===sha);
   if(found.length!==1)blockers.push({path,reason:'artifact_missing_or_ambiguous',name});
  }
 }
 return {sha,technicalEvidenceComplete:blockers.length===0,blockers,productionApproved:false,requiresDeviceTests:true,requiresPartnerApproval:true,requiresDeploymentRehearsal:true};
}
