import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {discoverPublicOrdersApk} from '../revisions/0.12/web/appReleases.mjs';
test('orders-only app exposes local printer setup but blocks automatic order spool commands',()=>{
 const src=readFileSync(new URL('../revisions/0.12/mobile_orders_0142.py',import.meta.url),'utf8');
 assert.match(src,/desktop=!ordersOnly&&nativeAvailable/);assert.match(src,/onReprint=\{ordersOnly\?\(onMobileCopy/);
 const java=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 assert.doesNotMatch(java,/addJavascriptInterface|PrintManager/);assert.match(java,/pitacco_pedidos=1/);assert.match(java,/Arrays\.asList\("device","paired","routes","setRoute","test","manualCopy"\)/);assert.match(java,/!isMainFrame\|\|!trusted\(source\)/);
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

test('manual copy uses a marked receipt and refuses other stores or unaccepted orders',async()=>{
 const {manualCopyJob}=await import('../revisions/0.12/web/mobileManualCopy.mjs');
 const order={id:'o',store_id:'s',status:'accepted',receipt:{items:[{name:'Açaí'}]},gross:20};
 const job=manualCopyJob(order,'s','42','Loja');
 assert.equal(job.manualCopy,true);assert.equal(job.receipt.display_number,'42');assert.equal(job.receipt.total,20);
 assert.throws(()=>manualCopyJob(order,'other','42','Loja'));
 assert.throws(()=>manualCopyJob({...order,status:'pending'},'s','42','Loja'));
});
test('manual copy never uses automatic queue and never retries uncertain output',async()=>{
 const {sendManualCopy}=await import('../revisions/0.12/web/mobileManualCopy.mjs');
 const calls=[];const order={id:'o',store_id:'s',status:'accepted',receipt:{items:[{name:'Açaí'}]}};
 const query={select(){return this},eq(k,v){calls.push([k,v]);return this},async maybeSingle(){return {data:order}}};
 const client={rpc:async(n)=>{calls.push(n);return {data:true}},from:n=>{calls.push(n);return query}};
 const state=await sendManualCopy({client,storeId:'s',orderId:'o',requestId:'r',call:async(n,args)=>{calls.push(n);if(n==='routes')return {balcao:{address:'10.0.0.2',width:58}};assert.equal(args.requestId,'r');throw Error('timeout')},render:(job,w)=>{assert.equal(w,58);assert.equal(job.manualCopy,true);return 'raster'},isActive:()=>true});
 assert.equal(state,'uncertain');assert.deepEqual(calls,['is_store_manager','orders',['store_id','s'],['id','o'],'routes','manualCopy']);
});
test('native manual copies have isolated persistent deduplication',()=>{
 const src=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/PrintEngine.java',import.meta.url),'utf8');
 assert.match(src,/key="copy_"\+store\+"_"\+request/);assert.match(src,/if\(!prior.isEmpty\(\)\)return prior/);
 const artwork=readFileSync(new URL('../revisions/0.12/web/receiptArtwork.mjs',import.meta.url),'utf8');assert.match(artwork,/SEGUNDA VIA — REIMPRESSÃO MANUAL/);
});

test('mobile device settings are on demand and shop branding is tenant scoped',()=>{
 const source=readFileSync(new URL('../revisions/0.12/web/MobileOrders.jsx',import.meta.url),'utf8');
 assert.match(source,/access.manager&&validReceiptLogoPath\(storeId,activeStore\?\.logo_path\)/);
 assert.match(source,/access.manager&&toolsOpen&&<section/);
 assert.match(source,/storeLogoPath=\{logoPath\}/);
 assert.doesNotMatch(source,/claim_print_jobs|pitacco_switch_print_device/);
});
test('manual copy never sends after authorization view is closed while artwork loads',async()=>{
 const {sendManualCopy}=await import('../revisions/0.12/web/mobileManualCopy.mjs');
 let active=true;const calls=[];
 const q={select(){return this},eq(){return this},async maybeSingle(){return {data:{id:'o',store_id:'s',status:'accepted',receipt:{items:[{name:'Açaí'}]}}}}};
 await assert.rejects(sendManualCopy({client:{rpc:async()=>({data:true}),from:()=>q},storeId:'s',orderId:'o',requestId:'r',isActive:()=>active,call:async n=>{calls.push(n);return {balcao:{address:'10.0.0.2',width:58}}},prepareOptions:async()=>{active=false;return {}},render:()=>{throw Error('must not render')}}),/Operação cancelada/);
 assert.deepEqual(calls,['routes']);
});
test('test printing uses saved width, enforced by native printer bridge',()=>{
 const setup=readFileSync(new URL('../revisions/0.12/web/MobilePrinterSetup.jsx',import.meta.url),'utf8');
 assert.match(setup,/const width=routes\[sector\]\?\.width===58\?58:80/);
 const native=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/PrintEngine.java',import.meta.url),'utf8');
 assert.match(native,/"test"\.equals\(command\)[\s\S]*?route.optInt\("width",80\)[\s\S]*?Largura da comanda divergente/);
});

test('mobile acceptance is a central policy, never an additional consumer',async()=>{
 const {acceptanceControl,changeMobileAcceptance}=await import('../revisions/0.12/web/mobileAcceptance.mjs');
 const rows=[{source:'proprio',enabled:true,mode:'manual'}];
 for(const connection of [null,{status:'offline',printer_computer_bound:true},{status:'connected',printer_computer_bound:false},{status:'unknown',printer_computer_bound:false}]){
  assert.equal(acceptanceControl(connection,rows).editable,false);
 }
 assert.deepEqual(acceptanceControl({status:'not_detected',printer_computer_bound:false},rows),{editable:true,mode:'manual'});
 const calls=[];let connection={status:'not_detected',printer_computer_bound:false};
 const query={select(){return this},async eq(k,v){assert.equal(k,'store_id');assert.equal(v,'s');return {data:rows}}};
 const client={from:()=>query,rpc:async(n,args)=>{calls.push(n);if(n==='is_store_manager')return {data:true};if(n==='pitacco_windows_connection')return {data:connection};assert.equal(n,'pitacco_set_global_acceptance_mode');assert.deepEqual(args,{p_store:'s',p_automatic:true});rows[0].mode='automatic';return {data:null}}};
 assert.equal((await changeMobileAcceptance({client,storeId:'s',automatic:true,isActive:()=>true})).mode,'automatic');
 assert.deepEqual(calls,['is_store_manager','pitacco_windows_connection','pitacco_set_global_acceptance_mode','pitacco_windows_connection']);
 connection={status:'offline',printer_computer_bound:true};calls.length=0;
 await assert.rejects(changeMobileAcceptance({client,storeId:'s',automatic:true,isActive:()=>true}),/reservado ao Windows/);
 assert.deepEqual(calls,['is_store_manager','pitacco_windows_connection']);
 const code=readFileSync(new URL('../revisions/0.12/web/mobileAcceptance.mjs',import.meta.url),'utf8');
 assert.doesNotMatch(code,/claim_print_jobs|accept_order|pitacco_switch_print_device|pitacco_set_auto_print/);
});
