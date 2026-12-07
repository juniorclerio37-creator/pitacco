import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';
export function verifyApproval(approval,release,revision){
 const fail=()=>{throw Error('APK ainda não homologado para Google Play, ou revisão/digest divergente')};
 if(!/^[a-f0-9]{40}$/.test(revision)||approval?.approved!==true||approval.revision!==revision||!/^\d+\.\d+\.\d+$/.test(approval.version||'')||!/^[a-f0-9]{64}$/.test(approval.apk_sha256||'')||!Number.isFinite(Date.parse(approval.approved_at))||typeof approval.approval_reference!=='string'||!approval.approval_reference.trim())fail();
 const tag='pitacco-entregador-v'+approval.version+'-'+revision.slice(0,12);
 if(release?.draft!==false||release.prerelease!==false||release.tag_name!==tag||!Number.isFinite(Date.parse(release.published_at))||Date.parse(approval.approved_at)<Date.parse(release.published_at))fail();
 const asset=release.assets?.find(a=>a.name==='Pitacco-Entregador-'+approval.version+'.apk');
 if(!asset||asset.digest!=='sha256:'+approval.apk_sha256||!(asset.size>100000)||asset.state!=='uploaded'||!release.assets.some(a=>a.name==='ASSINATURA-ANDROID.txt'&&a.state==='uploaded')||!release.assets.some(a=>a.name==='SHA256-ANDROID.txt'&&a.state==='uploaded'))fail();
 return {revision,version:approval.version,sha256:approval.apk_sha256};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 const [a,r,sha]=process.argv.slice(2);
 const result=verifyApproval(JSON.parse(readFileSync(a,'utf8')),JSON.parse(readFileSync(r,'utf8')),sha);
 console.log('APK homologado:',result.version,result.revision);
}
