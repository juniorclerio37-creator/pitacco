import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {discoverPublicOrdersApk} from '../revisions/0.12/web/appReleases.mjs';
test('orders-only app exposes local printer setup and a separate gated automatic queue',()=>{
 const src=readFileSync(new URL('../revisions/0.12/mobile_orders_0142.py',import.meta.url),'utf8');
 assert.match(src,/desktop=!ordersOnly&&nativeAvailable/);assert.match(src,/onReprint=\{ordersOnly\?\(onMobileCopy/);
 const java=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 assert.doesNotMatch(java,/addJavascriptInterface|PrintManager/);assert.match(java,/pitacco_pedidos=1/);assert.match(java,/Arrays\.asList\("device","paired","routes","setRoute","test","manualCopy"\)/);assert.match(java,/!isMainFrame\|\|!trusted\(source\)/);
});
test('download only matches a published official companion release',async()=>{
 const tag='pitacco-pedidos-v1.0.0-123456789abc',filename='Pitacco-Pedidos-1.0.0.apk',url='https://github.com/juniorclerio37-creator/pitacco/releases/download/'+tag+'/'+filename;
 const entry={tag_name:tag,published_at:'2026-12-03T19:53:26Z',assets:[{name:filename,browser_download_url:url,size:100}]};
 assert.equal(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[{...entry,prerelease:true}]})),null);
 assert.deepEqual(await discoverPublicOrdersApk(async()=>({ok:true,json:async()=>[entry]})),{url,version:'1.0.0',filename,published_at:entry.published_at});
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

test('Windows presence is informational, not an independent Android print prerequisite',()=>{const source=readFileSync(new URL('../revisions/0.12/web/MobileOrders.jsx',import.meta.url),'utf8');assert.match(source,/pitacco_windows_connection/);assert.match(source,/não depende da presença do Windows/);assert.doesNotMatch(source,/Automação Android bloqueada|transferência explícita pelo computador/);});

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
 assert.match(source,/\{storeId&&access\.manager&&<>[\s\S]*?\{toolsOpen&&<>[\s\S]*?<section className="orders-device-panel"/);
 assert.match(source,/<dialog ref=\{dialog\}/);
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

test('candidate Android queue uses a single authorized job and never resends uncertain output',async()=>{
 const {processMobilePrintJob}=await import('../revisions/0.12/web/mobileAutomaticPrint.mjs');
 const job={id:'j',store_id:'s',device_id:'d',sector:'balcao',state:'claimed'};
 const calls=[];let prior='',authorized=true,active=true,sendFails=true;
 const rpc=async(n,args)=>{calls.push([n,args.p_state]);if(n==='pitacco_windows_print_authorized_ids')return authorized?['j']:[];if(n==='pitacco_android_begin_print')return true};
 const call=async(n)=>{calls.push([n]);if(n==='jobStatus')return prior;if(n==='prepare')return 'ready';if(n==='send'){if(sendFails)throw Error('timeout');return 'submitted'}};
 const run=overrides=>processMobilePrintJob({job,storeId:'s',device:'d',rpc,call,render:async()=> 'raster',isActive:()=>active,...overrides});
 assert.equal(await run(),'uncertain');
 assert.equal(calls.filter(([n])=>n==='send').length,1);
 assert.deepEqual(calls.filter(([n])=>n==='ack_print_job').map(x=>x[1]),['saved','uncertain']);
 prior='uncertain';calls.length=0;assert.equal(await run(),'uncertain');assert.ok(!calls.some(([n])=>n==='send'));
 prior='';calls.length=0;assert.equal(await run({job:{...job,state:'saved'}}),'uncertain');assert.ok(!calls.some(([n])=>n==='prepare'||n==='send'));
 authorized=false;calls.length=0;assert.equal(await run(),'skipped');assert.ok(!calls.some(([n])=>n==='send'));
 authorized=true;active=true;calls.length=0;assert.equal(await run({render:async()=>{active=false;return 'raster'}}),'skipped');assert.ok(!calls.some(([n])=>n==='prepare'||n==='send'));
});
test('server candidate serializes claims and refuses Android takeover from an existing Windows binding',()=>{
 const sql=readFileSync(new URL('../supabase/migrations/20261203002000_mobile_print_device_lock.sql',import.meta.url),'utf8');
 const claim=sql.slice(sql.indexOf('create or replace function public.claim_print_jobs'),sql.indexOf('alter table public.print_devices'));
 assert.ok(claim.indexOf('for update;')<claim.indexOf('with picked'));
 const bind=sql.slice(sql.indexOf('create or replace function public.pitacco_bind_android_print_device'),sql.indexOf('create or replace function public.pitacco_switch_print_device'));
 assert.match(bind,/for update;[\s\S]*?select \* into binding/);
 assert.match(bind,/binding.platform='android'/);
 assert.match(bind,/pitacco_windows_presence[\s\S]*?90 seconds/);
 assert.match(bind,/state in \('claimed','saved','printing','uncertain'\)/);
 assert.match(bind,/revoke all on function public.pitacco_bind_android_print_device\(uuid,uuid\) from public,anon,authenticated/);
});

test('lost one-use permit response cannot lead to a second automatic send',async()=>{
 const {processMobilePrintJob}=await import('../revisions/0.12/web/mobileAutomaticPrint.mjs');
 const job={id:'j',store_id:'s',device_id:'d',sector:'balcao',state:'saved'};
 let permitIssued=false,sends=0,acks=0;
 const rpc=async(n,args)=>{
  if(n==='pitacco_windows_print_authorized_ids')return ['j'];
  if(n==='pitacco_android_begin_print'){if(permitIssued)return false;permitIssued=true;throw Error('lost response')}
  if(args.p_state==='uncertain'){acks++;if(acks===1)throw Error('lost ACK')}
 };
 const call=async n=>{if(n==='jobStatus')return 'ready';if(n==='send'){sends++;return 'submitted'}};
 const run=()=>processMobilePrintJob({job,storeId:'s',device:'d',rpc,call,render:async()=> 'raster',isActive:()=>true});
 await assert.rejects(run(),/lost ACK/);assert.equal(await run(),'uncertain');assert.equal(sends,0);
});

test('merchant FCM ingress is separate, scoped, deduplicated and disabled until registration',()=>{
 const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
 const root='pedidos/android-app/app/src/main/';
 const service=read(root+'java/br/com/pitacco/pedidos/MerchantOrderMessagingService.java');
 assert.match(service,/merchant_order_arrival_v1/);
 assert.match(service,/message.getNotification\(\)!=null/);
 assert.match(service,/registration.equals\(prefs.getString\("registration",""\)\)/);
 assert.match(service,/prefs.contains\(key\)/);
 assert.match(service,/putLong\(key,now\).commit\(\)/);
 assert.doesNotMatch(service,/PrintEngine|claim_print_jobs|accept_order/);
 const manifest=read(root+'AndroidManifest.xml');
 assert.match(manifest,/firebase_messaging_auto_init_enabled" android:value="false"/);
 assert.match(manifest,/MerchantOrderMessagingService" android:exported="false"/);
 const activity=read(root+'java/br/com/pitacco/pedidos/MainActivity.java');
 assert.doesNotMatch(activity,/merchant-order-push/);
 const audio=read('scripts/build-pedidos-alert-audio.py');
 assert.match(audio,/bell.wav/);assert.match(audio,/voice.ogg/);
});

test('merchant push payload contains no receipt data or courier notification',async()=>{
 const {merchantFirebaseMessage}=await import('../supabase/functions/merchant-order-push/message.mjs');
 const id='a0000000-0000-0000-0000-000000000001';
 const payload=merchantFirebaseMessage({event_id:id,store_id:id,order_id:id,registration_id:id,created_ms:1000,token:'a'.repeat(60),customer:'secret',receipt:{phone:'secret'}});
 assert.deepEqual(Object.keys(payload.message.data).sort(),['created_ms','kind','order_id','registration_id','store_id']);
 assert.equal(payload.message.data.kind,'merchant_order_arrival_v1');
 assert.equal(payload.message.android.priority,'HIGH');
 assert.equal(payload.message.notification,undefined);
 assert.throws(()=>merchantFirebaseMessage({}));
});

test('merchant dispatcher preflight and authentication cannot consume orders',async()=>{
 const {createMerchantOrderPush}=await import('../supabase/functions/merchant-order-push/handler.mjs');
 const calls=[];
 const handler=createMerchantOrderPush({url:'https://fixture.invalid',serviceKey:'fixture',cronSecret:'secret',account:{project_id:'fixture',private_key:'fixture',client_email:'fixture'},getAccessToken:async()=> 'oauth',fetcher:async url=>{calls.push(String(url));throw Error('unexpected')}});
 const request=(action,token='secret')=>new Request('https://fixture.invalid',{method:'POST',headers:{authorization:'Bearer '+token,'content-type':'application/json'},body:JSON.stringify({action})});
 assert.equal((await handler(request('dispatch','wrong'))).status,401);
 assert.equal((await handler(request('preflight'))).status,200);
 assert.deepEqual(calls,[]);
});
test('merchant dispatcher only claims merchant queue and confirms exact event',async()=>{
 const {createMerchantOrderPush}=await import('../supabase/functions/merchant-order-push/handler.mjs');
 const id='a0000000-0000-0000-0000-000000000001',event={event_id:id,store_id:id,order_id:id,registration_id:id,created_ms:1000,token:'a'.repeat(60)};
 const calls=[];
 const handler=createMerchantOrderPush({url:'https://fixture.invalid',serviceKey:'fixture',cronSecret:'secret',account:{project_id:'fixture',private_key:'fixture',client_email:'fixture'},getAccessToken:async()=> 'oauth',fetcher:async(url,opts)=>{
  const path=new URL(url).pathname,body=JSON.parse(opts.body);calls.push(path);
  if(path.endsWith('/pitacco_claim_merchant_push'))return Response.json([event]);
  if(path.endsWith('/messages:send')){assert.equal(body.message.data.kind,'merchant_order_arrival_v1');assert.equal(body.message.notification,undefined);return Response.json({name:'fixture'})}
  assert.ok(path.endsWith('/pitacco_finish_merchant_push'));
  assert.deepEqual(body,{p_event:id,p_token:event.token,p_result:'sent'});
  return new Response(null,{status:204});
 }});
 const res=await handler(new Request('https://fixture.invalid',{method:'POST',headers:{authorization:'Bearer secret','content-type':'application/json'},body:'{"action":"dispatch"}'}));
 assert.deepEqual(await res.json(),{processed:1,sent:1,retry:0});
 assert.ok(calls.every(p=>!p.includes('courier')));
});

test('merchant registration is scoped and canceled registration is revoked',async()=>{
 const {registerMobilePush}=await import('../revisions/0.12/web/mobilePushRegistration.mjs');
 const ids=Array.from({length:5},(_,i)=>'a0000000-0000-0000-0000-00000000000'+(i+1));
 const [storeId,userId,deviceId,nonce,reg]=ids;
 let active=true;const calls=[];
 const client={rpc:async(n,args)=>{calls.push(n);if(n==='is_store_manager')return {data:true};if(n==='pitacco_register_merchant_push'){active=false;return {data:{registration_id:reg,expires_ms:1000}}}assert.deepEqual(args,{p_device:deviceId,p_registration:reg});return {data:null}}};
 const call=async(n)=>{calls.push(n);if(n==='pushState')return {};if(n==='pushPrepare')return {deviceId,nonce,token:'token'};throw Error('Unexpected activation')};
 await assert.rejects(registerMobilePush({client,call,storeId,userId,isActive:()=>active}),/Registro indisponível/);
 assert.deepEqual(calls,['pushState','is_store_manager','pushPrepare','pitacco_register_merchant_push','pitacco_unregister_merchant_push']);
});
test('foreground queue honors the shared native deduplication claim',async()=>{
 const {mobileOrderAudio}=await import('../revisions/0.12/web/mobileOrderAudio.mjs');const played=[];
 const q=mobileOrderAudio({claim:async row=>row.id!=='already-pushed',play:async kind=>played.push(kind)});
 q.announce([{id:'already-pushed'},{id:'new'}]);await q.test();
 assert.deepEqual(played,['bell','voice','bell','voice']);
});

test('Independent Android printing has no claim or repeating poll with all sectors disabled',()=>{
 const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
 const panel=read('revisions/0.12/web/MobileAutoPrintPanel.jsx');
 assert.match(panel,/enabled!==true\)return \{pilot:false\}/);
 assert.match(panel,/state.config.legacy_same_device\|\|!sectors.length\)return/);
 assert.match(panel,/!androidRoutesReady\(sectors,state.routes\)/);
 assert.match(panel,/current.current\?\.config\?\.routes\?\.some\(r=>r.enabled\)\)timer=setTimeout/);
 assert.match(panel,/pitacco_claim_device_print/);
 assert.match(panel,/independent:true/);
 assert.match(panel,/p_test_confirmed:enable/);
 assert.doesNotMatch(panel,/pitacco_bind_android_print_device|pitacco_switch_print_device|pitacco_windows_connection/);
 const sql=read('docs/sql/device-print-independent.sql');
 assert.match(sql,/enabled boolean not null default false/);
 assert.match(sql,/unique\(source_job_id,device_id\)/);
 assert.match(sql,/r.enabled and new.accepted_at>=r.enabled_since/);
 assert.match(sql,/after insert or update of status,receipt,accepted_at,preparation_status on public.orders/);
 assert.match(sql,/references pitacco_private.device_print_sources\(id\)/);
 assert.doesNotMatch(sql,/join public.print_jobs|pitacco_private.print_job_is_current\(j\)|after insert on public.print_jobs/);
 const setup=read('revisions/0.12/web/MobilePrinterSetup.jsx');
 assert.match(setup,/p_enabled:false,p_test_confirmed:false/);
 assert.match(setup,/pitacco-print-route-changed/);
});
test('Independent Android delivery uses only its own RPCs and never resends an uncertain job',async()=>{
 const {processMobilePrintJob}=await import('../revisions/0.12/web/mobileAutomaticPrint.mjs');
 const job={id:'delivery-a',store_id:'s',device_id:'a',sector:'balcao',state:'claimed'};
 const calls=[];let prior='',sends=0;
 const rpc=async(n,args)=>{calls.push([n,args]);if(n==='pitacco_device_print_authorized_ids')return [job.id];if(n==='pitacco_begin_device_print')return true};
 const call=async n=>{if(n==='jobStatus')return prior;if(n==='prepare')return 'ready';if(n==='send'){sends++;throw Error('timeout')}};
 const run=()=>processMobilePrintJob({job,storeId:'s',device:'a',rpc,call,render:async()=> 'raster',isActive:()=>true,independent:true});
 assert.equal(await run(),'uncertain');assert.equal(sends,1);
 assert.ok(calls.every(([n])=>['pitacco_device_print_authorized_ids','pitacco_ack_device_print','pitacco_begin_device_print'].includes(n)));
 assert.deepEqual(calls.filter(([n])=>n==='pitacco_ack_device_print').map(x=>x[1].p_state),['saved','uncertain']);
 prior='uncertain';assert.equal(await run(),'uncertain');assert.equal(sends,1);
});

test('managed merchant Firebase account is fetched only after authorization and checked against the project',async()=>{
 const {createMerchantOrderPush}=await import('../supabase/functions/merchant-order-push/handler.mjs');
 let loads=0,oauth=0;
 let account={project_id:'wrong-project',private_key:'fixture',client_email:'fixture'};
 const handler=createMerchantOrderPush({url:'https://fixture.invalid',serviceKey:'fixture',expectedProject:'pitacco-f30dd',verifyCron:async t=>t==='merchant-secret',loadAccount:async()=>{loads++;return account},getAccessToken:async()=>{oauth++;return 'token'},fetcher:async()=>{throw Error('preflight must not claim')}});
 const request=token=>new Request('https://fixture.invalid',{method:'POST',headers:{authorization:'Bearer '+token},body:'{"action":"preflight"}'});
 assert.equal((await handler(request('courier-secret'))).status,401);
 assert.equal(loads,0);
 assert.equal((await handler(request('merchant-secret'))).status,503);
 assert.equal(oauth,0);
 account={...account,project_id:'pitacco-f30dd'};
 const res=await handler(request('merchant-secret'));
 assert.deepEqual(await res.json(),{ready:true,phase:'firebase_oauth',dispatched:false});
 assert.equal(oauth,1);
});

test('VPS Firebase RPC envelope unwraps only the configured merchant project',async()=>{
 const {managedFirebaseAccount}=await import('../supabase/functions/merchant-order-push/message.mjs');
 const account={project_id:'pitacco-f30dd',private_key:'fixture-key',client_email:'fixture@example.invalid'};
 assert.deepEqual(managedFirebaseAccount({account}),account);
 assert.throws(()=>managedFirebaseAccount(account),/configuration/);
 assert.throws(()=>managedFirebaseAccount({account:{...account,project_id:'wrong'}}),/configuration/);
 assert.throws(()=>managedFirebaseAccount({account:{...account,private_key:''}}),/configuration/);
 assert.throws(()=>managedFirebaseAccount({account:null}),/configuration/);
});

test('merchant launcher uses the approved Windows shopping bag, not the courier motorcycle',()=>{
 const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
 const root='pedidos/android-app/app/src/main/';
 const icon=read(root+'res/drawable/ic_pitacco.xml');
 const windows=read('revisions/0.12/web/public/pitacco-windows-icon.svg');
 const courier=read('entregador/android-app/app/src/main/res/drawable/ic_pitacco.xml');
 for(const match of windows.matchAll(/<path\b[^>]*\bd="([^"]+)"/g))assert.ok(icon.includes('android:pathData="'+match[1]+'"'));
 assert.match(icon,/#FF4554/);assert.match(icon,/#C61D36/);
 assert.notEqual(icon,courier);
 assert.match(read(root+'AndroidManifest.xml'),/android:icon="@drawable\/ic_pitacco"/);
 assert.match(read(root+'java/br/com/pitacco/pedidos/MerchantOrderMessagingService.java'),/setSmallIcon\(R.drawable.ic_order_notification\)/);
});

test('companion visual layout is scoped and phone cards are not Windows columns',()=>{
 const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
 const source=read('web/Pedidos.jsx'),css=read('web/mobile-orders.css');
 assert.match(read('mobile_orders_0142.py'),/mobileLayout=\{ordersOnly\}/);
 assert.match(source,/mobileLayout\?" mobile-order-board"/);
 assert.match(source,/const boardGroups=mobileLayout\?/);
 assert.match(source,/mobileLayout&&<div className="mobile-order-search"/);
 assert.match(css,/@media\(max-width:640px\)[\s\S]*?grid-template-columns:minmax\(0,1fr\)/);
 assert.match(css,/pedidos-card-actions>button\{min-height:44px/);
 assert.match(css,/mobile-order-board .pedidos-tabs\{display:flex;flex-wrap:nowrap;overflow-x:auto/);
 assert.match(css,/pitacco-theme-dark/);
 assert.match(read('web/MobileOrders.jsx'),/aria-label="Sair da conta"/);
});

test('merchant settings are reachable only through the gear and do not unmount the print consumer',()=>{
 const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
 const ui=read('web/MobileOrders.jsx'),overlay=read('mobile_orders_0142.py'),css=read('web/mobile-orders.css');
 assert.match(ui,/src="\/pitacco-windows-icon.svg"/);
 assert.match(ui,/aria-label="Configurações" aria-haspopup="dialog"/);
 assert.match(ui,/<dialog ref=\{dialog\}/);
 assert.match(ui,/d\.showModal\(\)/);
 assert.match(ui,/onMobileStatus=\{setSync\}/);
 assert.equal((ui.match(/<MobileAutoPrintPanel /g)||[]).length,1);
 assert.match(overlay,/!ordersOnly&&\['Painel','Pedidos'\].includes\(view\)&&soundControl/);
 assert.match(css,/\.mobile-tablet-active\{display:grid;grid-template-columns:repeat\(var\(--tablet-columns,3\),minmax\(0,1fr\)\)[^}]*overflow:hidden/);
 assert.match(css,/\.mobile-tablet-active>\.pedidos-stage-column\{[^}]*overflow-y:auto;overflow-x:hidden/);
 assert.match(read('web/Pedidos.jsx'),/tabletActiveStages=new Set\(tabletMainStageIds\(tabletMode,tabletWide\)\)/);
 assert.match(read('web/Pedidos.jsx'),/!mobileLayout&&\(merchantLayout\?/);
 assert.match(read('web/Pedidos.jsx'),/tabletMode==='automatic'&&tabletPendingCount>0/);
 assert.doesNotMatch(read('web/Pedidos.jsx'),/className="mobile-active-overview"/);
 assert.match(css,/#ed7028/);
});

test('mobile sync errors clear after successful polling without clearing action errors',()=>{
 const overlay=readFileSync(new URL('../revisions/0.12/mobile_orders_0142.py',import.meta.url),'utf8');
 const ui=readFileSync(new URL('../revisions/0.12/web/MobileOrders.jsx',import.meta.url),'utf8');
 assert.ok(overlay.includes("if(ordersOnly)setMobileSyncError('')"));
 assert.ok(overlay.includes("else setError(e.message||String(e))"));
 assert.match(ui,/sync\?\.storeId===storeId&&sync.error/);
 assert.ok(ui.includes('Os dados exibidos podem estar desatualizados.'));
});

test('companion diagnostics identify the failed route without leaking credentials or request data',async()=>{
 const {mobileDiagnosticFetch,mobileConnectionSnapshot}=await import('../revisions/0.12/web/mobileConnectionDiagnostics.mjs');
 const wrapped=mobileDiagnosticFetch(async()=>{throw TypeError('secret-token')});
 await assert.rejects(wrapped('https://api.pitacco.com.br/rest/v1/rpc/pitacco_daily_operational_orders?secret=hidden',{method:'POST',headers:{Authorization:'Bearer secret-token'},body:'private customer'}));
 const row=mobileConnectionSnapshot()[0];
 assert.equal(row.endpoint,'api.pitacco.com.br/rest/v1/rpc/pitacco_daily_operational_orders');
 assert.equal(row.result,'Falha de transporte (sem resposta HTTP)');
 assert.doesNotMatch(JSON.stringify(row),/secret|private customer/);
 const response=await mobileDiagnosticFetch(async()=>new Response('',{status:503}))('https://api.pitacco.com.br/rest/v1/orders');
 assert.equal(response.status,503);assert.equal(mobileConnectionSnapshot()[0].result,'HTTP 503');
});

test('merchant native viewport reserves system bars, display cutout and keyboard outside WebView',()=>{
 const root='../pedidos/android-app/app/src/main/';
 const java=readFileSync(new URL(root+'java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 const manifest=readFileSync(new URL(root+'AndroidManifest.xml',import.meta.url),'utf8');
 assert.match(java,/setContentView\(safeContent\(web\)\)/);
 assert.match(java,/root\.addView\(content,new android\.widget\.FrameLayout\.LayoutParams\(-1,-1\)\)/);
 assert.match(java,/window\.setDecorFitsSystemWindows\(false\)/);
 assert.match(java,/root\.setOnApplyWindowInsetsListener/);
 for(const type of ['systemBars','displayCutout','ime'])assert.ok(java.includes('WindowInsets.Type.'+type+'()'));
 assert.match(java,/v\.setPadding\(safe.left,safe.top,safe.right,safe.bottom\)/);
 assert.match(java,/return android\.view\.WindowInsets\.CONSUMED/);
 assert.match(java,/onViewAttachedToWindow[\s\S]*?view\.requestApplyInsets\(\)/);
 assert.doesNotMatch(java,/web\.setOnApplyWindowInsetsListener/);
 assert.match(java,/APPEARANCE_LIGHT_STATUS_BARS/);
 assert.match(manifest,/android:windowSoftInputMode="adjustResize"/);
});

test('Bluetooth picker asks for nearby permission, then native activation and lists only after confirmation',()=>{
 const root='../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/';
 const java=readFileSync(new URL(root+'MainActivity.java',import.meta.url),'utf8');
 const engine=readFileSync(new URL(root+'PrintEngine.java',import.meta.url),'utf8');
 const ui=readFileSync(new URL('../revisions/0.12/web/MobilePrinterSetup.jsx',import.meta.url),'utf8');
 const bridge=readFileSync(new URL('../revisions/0.12/web/mobilePrintBridge.mjs',import.meta.url),'utf8');
 assert.match(java,/requestPermissions\(new String\[\]\{Manifest.permission.BLUETOOTH_CONNECT\},REQUEST_BT_PERMISSION\)/);
 assert.match(java,/grantResults\[0\]==PackageManager.PERMISSION_GRANTED\)continuePaired\(true\)/);
 assert.match(java,/BluetoothAdapter.ACTION_REQUEST_ENABLE/);
 assert.match(java,/resultCode==RESULT_OK\)continuePaired\(false\)/);
 assert.match(java,/request.engine.run\("paired",new JSONObject\(\)\)/);
 assert.doesNotMatch(java,/adapter\.enable\(/);
 assert.match(engine,/Bluetooth desligado ou indisponível/);
 assert.match(bridge,/command==='paired'\?120000:45000/);
 assert.match(ui,/Dispositivos Bluetooth pareados/);
 assert.match(ui,/Nenhum dispositivo pareado/);
});

test('Wi-Fi discovery is explicit, bounded to active private Wi-Fi subnet, and does not print',()=>{
 const root='../pedidos/android-app/app/src/main/';
 const java=readFileSync(new URL(root+'java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 const engine=readFileSync(new URL(root+'java/br/com/pitacco/pedidos/PrintEngine.java',import.meta.url),'utf8');
 const manifest=readFileSync(new URL(root+'AndroidManifest.xml',import.meta.url),'utf8');
 const ui=readFileSync(new URL('../revisions/0.12/web/MobilePrinterSetup.jsx',import.meta.url),'utf8');
 const discovery=engine.slice(engine.indexOf('private JSONArray discoverWifi()'),engine.indexOf(' synchronized Object run('));
 assert.match(java,/"discoverWifi"\.equals\(command\)/);
 assert.match(manifest,/android.permission.ACCESS_NETWORK_STATE/);
 assert.match(discovery,/getActiveNetwork\(\)/);
 assert.match(discovery,/TRANSPORT_WIFI/);
 assert.match(discovery,/TRANSPORT_VPN/);
 assert.match(discovery,/Math.max\(24,selected.getPrefixLength\(\)\)/);
 assert.match(discovery,/if\(!localIp\(address\)\)continue/);
 assert.match(discovery,/network.getSocketFactory\(\).createSocket\(\)/);
 assert.match(discovery,/InetSocketAddress\(address,9100\),400/);
 assert.match(discovery,/invokeAll\(tasks,14000,/);
 assert.doesNotMatch(discovery,/getOutputStream|transmit\(|save\(|setRoute/);
 assert.match(ui,/mobileCall\('discoverWifi'\)/);
 assert.match(ui,/Possíveis impressoras Wi-Fi/);
 assert.match(ui,/IP manual/);
});

test('merchant push renews only an opted-in matching scope nearing expiry or refreshed token',async()=>{
 const {shouldRenewMobilePush}=await import('../revisions/0.12/web/mobilePushRegistration.mjs');
 const store='00000000-0000-4000-8000-000000000001',user='00000000-0000-4000-8000-000000000002',reg='00000000-0000-4000-8000-000000000003',now=1700000000000;
 const state={storeId:store,userId:user,registrationId:reg,expiresMs:now+24*3600000};
 assert.equal(shouldRenewMobilePush({},store,user,now),false);
 assert.equal(shouldRenewMobilePush(state,store,user,now),false);
 assert.equal(shouldRenewMobilePush({...state,expiresMs:now+5*3600000},store,user,now),true);
 assert.equal(shouldRenewMobilePush({...state,registrationId:'',expiresMs:0},store,user,now),true);
 assert.equal(shouldRenewMobilePush({...state,userId:reg},store,user,now),false);
 const hook=readFileSync(new URL('../revisions/0.12/web/MobilePushSettings.jsx',import.meta.url),'utf8');
 assert.match(hook,/renewOnly:true/);assert.match(hook,/Date.now\(\)-lastRenew<300000/);
 const native=readFileSync(new URL('../pedidos/android-app/app/src/main/java/br/com/pitacco/pedidos/MainActivity.java',import.meta.url),'utf8');
 assert.match(native,/!pushArgs.optBoolean\("renewOnly",false\)/);
});
