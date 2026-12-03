import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {mobileQueueEligible} from '../mobilePrintBridge.mjs';
import {discoverPublicPedidosInstaller} from '../appReleases.mjs';

test('Android only submits a claimed or saved job authorized for this exact bound device',()=>{
 const job={id:'j',store_id:'s',device_id:'d',state:'claimed'};
 assert.equal(mobileQueueEligible(job,['j'],'s','d'),true);
 assert.equal(mobileQueueEligible({...job,state:'saved'},['j'],'s','d'),true);
 for(const state of ['submitted','uncertain','error','pending'])assert.equal(mobileQueueEligible({...job,state},['j'],'s','d'),false);
 assert.equal(mobileQueueEligible(job,['j'],'s','another-device'),false);
 assert.equal(mobileQueueEligible(job,['j'],'other-store','d'),false);
 assert.equal(mobileQueueEligible(job,[],'s','d'),false);
});
test('mobile order-only shell shares authenticated store access, operations and global acceptance',()=>{
 const shell=readFileSync(new URL('../MobileOrdersApp.jsx',import.meta.url),'utf8');
 const operations=readFileSync(new URL('../Operations.jsx',import.meta.url),'utf8');
 const panel=readFileSync(new URL('../MobilePrintPanel.jsx',import.meta.url),'utf8');
 assert.match(shell,/useStoreManagerAccess/);
 assert.match(shell,/pitacco_my_merchant_stores/);
 assert.match(shell,/pitacco_store_features/);
 assert.match(shell,/mobileOrders=\{true\}/);
 assert.match(shell,/OperationalShortcuts/);
 assert.match(operations,/popupLayout=\{desktop\|\|mobileOrders\}/);
 assert.match(operations,/if\(mobileOrders\)\{if\(window.confirm/);
 assert.match(panel,/bound!==device/);
 assert.match(panel,/pitacco_switch_print_device/);
 assert.match(panel,/pitacco_windows_print_authorized_ids/);
 assert.match(panel,/if\(previous==='submitted'\|\|previous==='uncertain'\)/);
 assert.match(panel,/await ack\('saved'\)/);
 assert.ok(panel.indexOf("await ack('saved')")<panel.indexOf("mobileCall('send'"));
 assert.doesNotMatch(panel,/window\.print|bind_print_device'\s*,/);
});
test('download only official stable Pedidos package with signature and digest assets',async()=>{
 const tag='pitacco-pedidos-v1.0.0-123456abcdef';
 const row={tag_name:tag,published_at:'2026-12-03T00:00:00Z',assets:[{name:'Pitacco-Pedidos-1.0.0.apk',size:100,browser_download_url:'https://github.com/juniorclerio37-creator/pitacco/releases/download/'+tag+'/Pitacco-Pedidos-1.0.0.apk'},{name:'SHA256-ANDROID.txt',size:100},{name:'ASSINATURA-ANDROID.txt',size:100}]};
 const request=rows=>async()=>({ok:true,json:async()=>rows});
 assert.equal((await discoverPublicPedidosInstaller(request([row]))).version,'1.0.0');
 for(const bad of [{...row,draft:true},{...row,prerelease:true},{...row,assets:row.assets.slice(0,1)},{...row,tag_name:'pitacco-entregador-v1.0.0-123456abcdef'},{...row,assets:[{...row.assets[0],browser_download_url:'https://other.invalid/app.apk'},...row.assets.slice(1)]}])assert.equal(await discoverPublicPedidosInstaller(request([bad])),null);
});
