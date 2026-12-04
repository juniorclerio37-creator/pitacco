const API='https://api.github.com/repos/juniorclerio37-creator/pitacco/releases?per_page=100';
const VERSION=/^[0-9]{1,6}[.][0-9]{1,6}[.][0-9]{1,6}$/;
const APK=/^https:\/\/github[.]com\/juniorclerio37-creator\/pitacco\/releases\/download\/pitacco-pedidos-v([0-9]+[.][0-9]+[.][0-9]+)-[0-9a-f]{12}\/Pitacco-Pedidos-([0-9]+[.][0-9]+[.][0-9]+)[.]apk$/;
export function compareOrdersVersions(a,b){
 if(!VERSION.test(a||'')||!VERSION.test(b||''))return null;
 const x=a.split('.').map(Number),y=b.split('.').map(Number);
 for(let i=0;i<3;i++)if(x[i]!==y[i])return x[i]>y[i]?1:-1;
 return 0;
}
export function verifiedOrdersApk(candidate){
 const version=String(candidate?.version||''),url=String(candidate?.url||''),filename=String(candidate?.filename||''),sha256=String(candidate?.sha256||'').toLowerCase();
 const m=url.match(APK);
 if(!VERSION.test(version)||!m||m[1]!==version||m[2]!==version||filename!=='Pitacco-Pedidos-'+version+'.apk'||!/^[0-9a-f]{64}$/.test(sha256))return null;
 return {version,url,filename,sha256};
}
export function latestOrdersUpdate(releases){
 if(!Array.isArray(releases))return null;
 const eligible=[];
 for(const r of releases){
  if(r.draft||r.prerelease||!r.published_at)continue;
  const version=/^pitacco-pedidos-v([0-9]+[.][0-9]+[.][0-9]+)-[0-9a-f]{12}$/.exec(r.tag_name||'')?.[1];
  if(!version)continue;
  for(const a of r.assets||[]){
   if(a.size<100000||a.size>50*1024*1024||!/^sha256:[0-9a-f]{64}$/.test(a.digest||''))continue;
   const candidate=verifiedOrdersApk({version,url:a.browser_download_url,filename:a.name,sha256:a.digest.slice(7)});
   if(candidate)eligible.push(candidate);
  }
 }
 return eligible.sort((a,b)=>compareOrdersVersions(b.version,a.version))[0]||null;
}
export async function discoverOrdersUpdate(request=fetch){
 let latest=null;
 for(let page=1;page<=5;page++){
  const response=await request(API+'&page='+page,{headers:{Accept:'application/vnd.github+json'},cache:'no-store',signal:AbortSignal.timeout(8000)});
  if(!response.ok)throw Error('Catálogo oficial indisponível');
  const releases=await response.json();
  if(!Array.isArray(releases))throw Error('Catálogo inválido');
  const candidate=latestOrdersUpdate(releases);
  if(candidate&&(!latest||compareOrdersVersions(candidate.version,latest.version)===1))latest=candidate;
  if(releases.length<100)break;
 }
 return latest;
}
