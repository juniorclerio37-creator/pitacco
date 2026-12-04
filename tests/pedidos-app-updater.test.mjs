import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {compareOrdersVersions,verifiedOrdersApk,latestOrdersUpdate,discoverOrdersUpdate} from '../revisions/0.12/web/ordersAppUpdate.mjs';
const base='https://github.com/juniorclerio37-creator/pitacco/releases/download/';
const hash='a'.repeat(64);
function release(version,options={}){
 const tag='pitacco-pedidos-v'+version+'-0123456789ab',filename='Pitacco-Pedidos-'+version+'.apk';
 return {tag_name:tag,published_at:'2026-12-04T12:00:00Z',assets:[{name:filename,browser_download_url:base+tag+'/'+filename,digest:'sha256:'+hash,size:200000}],...options};
}
test('only strictly validated Pedidos stable releases, highest version wins',()=>{
 const r=latestOrdersUpdate([release('1.0.9'),release('1.0.10'),release('9.0.0',{draft:true}),release('9.1.0',{prerelease:true}),release('10.0.0',{tag_name:'pitacco-entregador-v10.0.0-0123456789ab'})]);
 assert.equal(r.version,'1.0.10');assert.equal(compareOrdersVersions(r.version,'1.0.9'),1);assert.equal(compareOrdersVersions('1.0.1','1.0.1'),0);assert.equal(compareOrdersVersions('1.0.1-teste','1.0.1'),null);
 assert.equal(verifiedOrdersApk({...r,sha256:''}),null);
 assert.equal(verifiedOrdersApk({...r,url:r.url.replace('github.com','evil.example')}),null);
 assert.equal(verifiedOrdersApk({...r,filename:'Pitacco-Entregador-1.0.10.apk'}),null);
 assert.equal(verifiedOrdersApk({...r,version:'1.0.11'}),null);
 const incomplete=release('1.0.20');delete incomplete.assets[0].digest;
 assert.equal(latestOrdersUpdate([incomplete]),null);
});
test('catalog pagination selects newest verified semantic version',async()=>{
 let count=0;const filler=Array.from({length:99},()=>({tag_name:'unrelated'}));
 const r=await discoverOrdersUpdate(async url=>{count++;assert.match(url,/api[.]github[.]com/);return {ok:true,json:async()=>count===1?[release('1.0.1'),...filler]:[release('1.0.2')]};});
 assert.equal(r.version,'1.0.2');assert.equal(count,2);
});
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('native updater is scoped to official Pedidos and validates integrity before installer',()=>{
 const s=read('pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/PedidosAppUpdater.java');
 assert.match(s,/BuildConfig.DEBUG/);assert.match(s,/br[.]com[.]pitacco[.]pedidos/);assert.match(s,/pitacco-pedidos-v/);
 assert.match(s,/if\(!sha[.]equals\(digest[.]toString\(\)\)\)/);assert.match(s,/!version[.]equals\(archive[.]versionName\)/);assert.match(s,/if\(!sameSigner\(destination\)\)/);assert.match(s,/canRequestPackageInstalls/);
 const a=read('pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java');
 assert.match(a,/PitaccoPedidosUpdater/);assert.match(a,/!isMainFrame\|\|!trusted\(source\)\|\|!START[.]equals\(view[.]getUrl\(\)\)/);assert.match(a,/setPositiveButton\("Baixar atualização"/);
 const ui=read('revisions/0.12/web/MobileOrders.jsx');assert.match(ui,/<OrdersUpdateBanner /);assert.match(ui,/<OrdersUpdateSettings /);
});
