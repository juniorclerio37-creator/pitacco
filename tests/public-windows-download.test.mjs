import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {discoverPublicWindowsInstaller,discoverPublicOrdersApk,ORDERS_DOWNLOAD_PAGE,releaseDate} from '../revisions/0.12/web/appReleases.mjs';

const base='https://github.com/juniorclerio37-creator/pitacco/releases/download/';
const windows=(tag,version,published_at,extra={})=>({tag_name:tag,name:'Pitacco Windows · v'+version+' · '+tag.slice(-12),published_at,assets:[{name:'Pitacco-Windows-Setup.exe',size:8000000,browser_download_url:base+tag+'/Pitacco-Windows-Setup.exe'}],...extra});
const current=windows('pitacco-windows-123abc456def','0.12.60','2026-12-03T15:58:16Z');
const ordersTag='pitacco-pedidos-v1.0.0-9e3b948b4f2d';
const orders={tag_name:ordersTag,published_at:'2026-12-03T19:53:26Z',assets:[{name:'Pitacco-Pedidos-1.0.0.apk',size:3015837,browser_download_url:base+ordersTag+'/Pitacco-Pedidos-1.0.0.apk'}]};
const request=entries=>async()=>Response.json(entries);

test('public Windows page discovers current stable official installer, ignoring APK and prerelease',async()=>{
 const draft=windows('pitacco-windows-ffffffffffff','9.0.0','2026-12-04T15:58:16Z',{draft:true});
 const pre=windows('pitacco-windows-eeeeeeeeeeee','9.0.1','2026-12-05T15:58:16Z',{prerelease:true});
 const wrong=windows('pitacco-windows-aaaaaaaaaaaa','9.0.2','2026-12-06T15:58:16Z',{assets:[{name:'Pitacco-Windows-Setup.exe',size:1,browser_download_url:base+'wrong-tag/Pitacco-Windows-Setup.exe'}]});
 const r=await discoverPublicWindowsInstaller(request([draft,orders,pre,wrong,current]));
 assert.equal(r.version,'0.12.60');
 assert.equal(r.url,current.assets[0].browser_download_url);
 assert.equal(r.published_at,current.published_at);
 assert.match(releaseDate(r.published_at),/03\/12\/2026.*12:58/);
 assert.equal(await discoverPublicWindowsInstaller(request([orders,wrong])),null);
});
test('Pedidos provides the official publication date, not the current clock',async()=>{
 const r=await discoverPublicOrdersApk(request([current,orders]));
 assert.equal(r.version,'1.0.0');
 assert.equal(r.published_at,orders.published_at);
 assert.match(releaseDate(r.published_at),/03\/12\/2026.*16:53/);
});
test('share URL is a public page that does not load merchant authentication or storage',()=>{
 assert.equal(ORDERS_DOWNLOAD_PAGE,'https://pitacco.com.br/baixar-pedidos/');
 const page=readFileSync(new URL('../marketing/baixar-pedidos.html',import.meta.url),'utf8');
 assert.ok(page.includes('discoverPublicOrdersApk'));
 assert.ok(!page.includes('discoverPublicWindowsInstaller'));
 assert.ok(page.includes('download.download=r.filename'));
 assert.ok(page.includes('id="download"'));
 assert.ok(page.includes('id="publication"'));
 assert.ok(!/supabase|createClient|localStorage|access_token/i.test(page));
 assert.ok(page.includes('Baixar o aplicativo não concede acesso'));
});
