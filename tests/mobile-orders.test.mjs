import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {discoverPublicOrdersApk} from '../revisions/0.12/web/appReleases.mjs';
test('orders-only app exposes local printer setup but blocks all order spool commands',()=>{
 const src=readFileSync(new URL('../revisions/0.12/mobile_orders_0142.py',import.meta.url),'utf8');
 assert.match(src,/desktop=!ordersOnly&&nativeAvailable/);assert.match(src,/onReprint=\{ordersOnly\?undefined/);
 const java=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 assert.doesNotMatch(java,/addJavascriptInterface|PrintManager/);assert.match(java,/pitacco_pedidos=1/);assert.match(java,/Arrays\.asList\("device","paired","routes","setRoute","test"\)/);assert.match(java,/!isMainFrame\|\|!trusted\(source\)/);
});
test('download only matches a published official companion release',async()=>{
 const tag='pitacco-pedidos-v1.0.0-123456789abc',filename='Pitacco-Pedidos-1.0.0.apk',url='https://github.com/juniorclerio37-creator/pitacco/releases/download/'+tag+'/'+filename;
 const entry={tag_name:tag,published_at:'2026-12-03',assets:[{name:filename,browser_download_url:url,size:100}]};
 assert.equal(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[{...entry,prerelease:true}]})),null);
 assert.deepEqual(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[entry]})),{url,version:'1.0.0',filename});
});

test('mobile and Windows share the canonical dispatch policy and backend assignment',()=>{
 const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
 assert.match(read('web/MobileOrders.jsx'),/<Operations\b[\s\S]*?ordersOnly=\{true\}/);
 const mount=read('mount_orders_045.py');
 assert.match(mount,/select\('dispatch_mode'\)\.eq\('id',storeId\)/);
 assert.match(mount,/dispatchMode=\{dispatchPolicy\}/);
 assert.match(mount,/onAssign=\{o=>\{setDispatchOnly\(true\);setDetail\(o\)\}\}/);
 const dialog=read('web/DeliveryDialog.jsx');
 assert.match(dialog,/rpc\('assign_order_courier'/);
 assert.match(dialog,/rpc\('pitacco_manage_own_delivery'/);
 assert.match(dialog,/p_expected_courier:delivery\.courier_id/);
 assert.match(dialog,/max_orders_per_trip/);
 assert.match(dialog,/p_confirm_deviation:confirm/);
});

test('offline or unknown Windows ownership never enables a second automatic printer',()=>{const source=readFileSync(new URL('../revisions/0.12/web/MobileOrders.jsx',import.meta.url),'utf8');assert.match(source,/pitacco_windows_connection/);assert.match(source,/printer_computer_bound===true/);assert.match(source,/Não haverá transferência automática/);assert.match(source,/Automação Android bloqueada/);});

test('official mobile audio queues one full sequence per new order',async()=>{
 const {mobileOrderAudio}=await import('../revisions/0.12/web/mobileOrderAudio.mjs');const played=[];
 const q=mobileOrderAudio({play:async kind=>{played.push(kind)}});
 q.announce([{id:'a'},{id:'b'},{id:'a'}]);await q.test();
 assert.deepEqual(played,['bell','voice','bell','voice','bell','voice']);
 q.close();await q.test();assert.equal(played.length,6);
});

test('local printer setup cannot consume or transfer automatic queue',()=>{const source=readFileSync(new URL('../revisions/0.12/web/MobilePrinterSetup.jsx',import.meta.url),'utf8');assert.doesNotMatch(source,/claim_print_jobs|pitacco_switch_print_device|ack_print_job|pitacco_set_auto_print/);assert.match(source,/mobileCall\('test'/);assert.match(source,/mobileCall\('setRoute'/);assert.match(source,/pitacco_cozinha/);});
