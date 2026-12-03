export const RELEASE_BUCKET = 'pitacco-installers';
export const RELEASE_LIMIT = 50 * 1024 * 1024;
export const COURIER_APP_URL = 'https://entregador.pitacco.com.br/';
export const releasePath = release => release.id + '/' + release.filename;
export const releaseDate = value => value ? new Intl.DateTimeFormat('pt-BR', {
  dateStyle:'short',timeStyle:'short',timeZone:'America/Sao_Paulo'
}).format(new Date(value)) : '';
export async function fileSha256(file) {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', await file.arrayBuffer()));
  return Array.from(digest, byte=>byte.toString(16).padStart(2,'0')).join('');
}
// Only official GitHub APK assets can be linked from the release catalog.
// Keep existing private bucket links for manually uploaded Windows/Android files.
export function officialCourierApkUrl(release) {
  if(release?.distribution_source!=='github_official' ||
     release.app!=='android' || release.channel!=='stable' ||
     !/^[0-9]+[.][0-9]+[.][0-9]+$/.test(String(release.version||'')) ||
     release.filename!=='Pitacco-Entregador-'+release.version+'.apk')return null;
  const url=String(release.external_download_url||'');
  const match=url.match(/^https:\/\/github[.]com\/juniorclerio37-creator\/pitacco\/releases\/download\/pitacco-entregador-v([0-9]+[.][0-9]+[.][0-9]+)-[0-9a-f]{12}\/Pitacco-Entregador-([0-9]+[.][0-9]+[.][0-9]+)[.]apk$/);
  if(!match || match[1]!==release.version || match[2]!==release.version)return null;
  return url;
}
export async function downloadRelease(client, release) {
  let url;
  if(release.distribution_source==='github_official') {
    url=officialCourierApkUrl(release);
    if(!url)throw Error('Link do APK oficial não corresponde à versão assinada.');
  } else {
    const {data,error}=await client.storage.from(RELEASE_BUCKET).createSignedUrl(releasePath(release),60,{download:release.filename});
    if(error || !data?.signedUrl)throw Error('Arquivo indisponível. Atualize a lista de versões.');
    url=data.signedUrl;
  }
  const link=document.createElement('a');
  link.href=url;
  link.download=release.filename;
  link.rel='noopener noreferrer';
  document.body.append(link);
  link.click();
  link.remove();
}


// A mesma ação de download existente sempre seleciona o instalador Windows
// oficial mais recente por data de publicação, mesmo com muitas versões Android.
const WINDOWS_PUBLIC_RELEASES = 'https://api.github.com/repos/juniorclerio37-creator/pitacco/releases?per_page=100';
const WINDOWS_ASSET = 'Pitacco-Windows-Setup.exe';

// Secondary distribution via a public GitHub release when no Super Admin
// release has been uploaded to the original private download bucket.
export async function discoverPublicWindowsInstaller(request = fetch) {
  const response = await request(WINDOWS_PUBLIC_RELEASES, {
    headers:{Accept:'application/vnd.github+json'}
  });
  if(!response.ok)throw Error('Não foi possível consultar o instalador Windows.');
  const entries = await response.json();
  if(!Array.isArray(entries))throw Error('Resposta inesperada da central de versões.');
  // GitHub's API order can differ from publication order (tags may predate
  // the release). Never offer an older installed build as the newest update.
  const byPublication=[...entries].sort((a,b)=>
    (Date.parse(b.published_at||b.created_at)||0)-
    (Date.parse(a.published_at||a.created_at)||0));
  for(const release of byPublication) {
    if(release.draft || release.prerelease || !/^pitacco-windows-[a-f0-9]{12}$/.test(release.tag_name||''))continue;
    const asset = release.assets?.find(item=>item.name===WINDOWS_ASSET);
    if(!asset?.browser_download_url || asset.size<=0)continue;
    const url = asset.browser_download_url;
    if(!url.startsWith('https://github.com/juniorclerio37-creator/pitacco/releases/download/')
      || !url.endsWith('/'+WINDOWS_ASSET))continue;
    const titleVersion=/^Pitacco Windows · v([0-9]+\.[0-9]+\.[0-9]+)(?: · [a-f0-9]{12})?$/.exec(release.name||'')?.[1]||null;
    const manifest=release.assets?.find(a=>a.name==='latest.json'&&a.browser_download_url===url.replace(/Pitacco-Windows-Setup[.]exe$/,'latest.json'));
    let version=titleVersion;
    if(!version&&manifest){try{const response=await request(manifest.browser_download_url,{signal:AbortSignal.timeout(5000)});if(response.ok){const data=await response.json();if(/^[0-9]+[.][0-9]+[.][0-9]+$/.test(data.version||'')&&data.platforms?.['windows-x86_64']?.url===url)version=data.version;}}catch{}}
    return {url,version,published_at:release.published_at||release.created_at};
  }
  return null;
}
export function downloadPublicWindowsInstaller(installer) {
  const url=installer?.url;
  if(typeof url!=='string'
    || !url.startsWith('https://github.com/juniorclerio37-creator/pitacco/releases/download/')
    || !url.endsWith('/'+WINDOWS_ASSET)) {
    throw Error('Instalador Windows indisponível.');
  }
  const link=document.createElement('a');
  link.href=url;
  link.download=WINDOWS_ASSET;
  // GitHub serves the release asset as an attachment: clicking the button starts
  // a download without opening GitHub in another tab or displaying its URL.
  link.rel='noopener noreferrer';
  document.body.append(link);link.click();link.remove();
}

// Pedidos has its own package and release tag. Never offer a test APK or the courier APK.
export async function discoverPublicPedidosInstaller(request=fetch){
 const response=await request(WINDOWS_PUBLIC_RELEASES,{headers:{Accept:'application/vnd.github+json'}});
 if(!response.ok)throw Error('Não foi possível consultar o Pitacco Pedidos.');
 const rows=await response.json();if(!Array.isArray(rows))return null;
 for(const r of [...rows].sort((a,b)=>Date.parse(b.published_at||0)-Date.parse(a.published_at||0))){
  if(r.draft||r.prerelease)continue;
  const match=/^pitacco-pedidos-v([0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{12}$/.exec(r.tag_name||'');
  if(!match)continue;
  const version=match[1],filename='Pitacco-Pedidos-'+version+'.apk';
  const expected='https://github.com/juniorclerio37-creator/pitacco/releases/download/'+r.tag_name+'/'+filename;
  const asset=r.assets?.find(a=>a.name===filename&&a.size>0&&a.browser_download_url===expected);
  if(asset&&r.assets.some(a=>a.name==='SHA256-ANDROID.txt'&&a.size>0)&&r.assets.some(a=>a.name==='ASSINATURA-ANDROID.txt'&&a.size>0))return {url:expected,filename,version,published_at:r.published_at};
 }
 return null;
}
