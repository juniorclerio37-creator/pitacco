import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {discoverPublicOrdersApk} from '../revisions/0.12/web/appReleases.mjs';
test('orders-only app never provides a native printing interface',()=>{
 const src=readFileSync(new URL('../revisions/0.12/mobile_orders_0142.py',import.meta.url),'utf8');
 assert.match(src,/desktop=!ordersOnly&&nativeAvailable/);assert.match(src,/onReprint=\{ordersOnly\?undefined/);
 const java=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 assert.doesNotMatch(java,/addJavascriptInterface|PrintManager|Bluetooth/);assert.match(java,/pitacco_pedidos=1/);
});
test('download only matches a published official companion release',async()=>{
 const tag='pitacco-pedidos-v1.0.0-123456789abc',filename='Pitacco-Pedidos-1.0.0.apk',url='https://github.com/juniorclerio37-creator/pitacco/releases/download/'+tag+'/'+filename;
 const entry={tag_name:tag,published_at:'2026-12-03',assets:[{name:filename,browser_download_url:url,size:100}]};
 assert.equal(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[{...entry,prerelease:true}]})),null);
 assert.deepEqual(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[entry]})),{url,version:'1.0.0',filename});
});
