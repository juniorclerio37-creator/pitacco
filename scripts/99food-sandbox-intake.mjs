#!/usr/bin/env node
// Staged VPS intake. Reuses the previously validated V3/V5/V8 modules.
// Never changes the receiver, refreshes credentials, sends provider POSTs,
// enables a pilot, dispatches a courier, or prints a physical receipt.
import {execFileSync} from 'node:child_process';
import {createDecipheriv,hkdfSync} from 'node:crypto';
import {pathToFileURL} from 'node:url';
import {processSandboxNewOrder} from '../supabase/functions/_shared/99food-sandbox-intake.mjs';
import {processSandboxCancellation} from '../supabase/functions/_shared/99food-sandbox-cancellation.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
import {createSandboxTransport} from '../supabase/functions/_shared/99food-sandbox-transport.mjs';
const scope=Object.freeze({environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3});
const args=process.argv.slice(2),mode=args[0];
if(args.length!==1||!['--check','--once'].includes(mode)){console.error('USO: node scripts/99food-sandbox-intake.mjs --check|--once');process.exit(2);}
const stage='/root/pitacco-migration/99food-values-v8-EGzKI3';
const scopeParams=[scope.storeId,scope.appId,scope.shopId,scope.appShopId,scope.revision];
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:12000,maxBuffer:8*1024*1024}).trim();
const quote=v=>{
 if(v===null)return 'NULL';
 if(typeof v==='number'&&Number.isSafeInteger(v))return String(v);
 if(typeof v!=='string'||v.length>2000000||!(/^[A-Za-z0-9_+\/=-]+$/).test(v))throw Error('invalid_parameter');
 return "'"+v+"'";
};
const query=(sql,p=[])=>{
 if(!/^SELECT\b/i.test(sql)||sql.includes(';'))throw Error('unexpected_sql');
 const bound=sql.replace(/\$(\d+)/g,(_,n)=>{const i=Number(n)-1;if(i<0||i>=p.length)throw Error('missing_parameter');return quote(p[i]);});
 const wrapped="SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+bound+") q;\n";
 try{return JSON.parse(docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],wrapped));}
 catch{throw Error('database_unavailable')}
};
const accountQuery="SELECT a.revision,t.token_cipher,t.expiration_raw FROM pitacco_99food_sandbox.account a JOIN pitacco_99food_sandbox.token_cache t USING(store_id,revision) JOIN pitacco_private.food99_intake_pilots p ON p.store_id=a.store_id AND p.enabled WHERE a.store_id=$1::uuid AND a.app_id=$2 AND a.shop_id=$3 AND a.app_shop_id=$4 AND a.revision=$5 AND a.enabled AND EXISTS(SELECT 1 FROM pitacco_99food_sandbox.enrollment e WHERE e.store_id=a.store_id) AND NOT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.token_gate g WHERE g.app_id=a.app_id AND g.reserved_until>clock_timestamp() AND NOT COALESCE((g.operation IN ('get','refresh') AND t.upkeep_confirmed_lease IS NOT NULL AND g.reserved_until=t.upkeep_confirmed_lease AND t.upkeep_confirmed_at IS NOT NULL AND t.updated_at=t.upkeep_confirmed_at),false)) LIMIT 2";
const getAccount=()=>{const rows=query(accountQuery,scopeParams);if(rows.length!==1)throw Error('account_or_token_unavailable');const a=rows[0];if(Number(a.revision)!==scope.revision||Number(a.expiration_raw)<Date.now()/1000+120)throw Error('token_expiring');return a;};
const exact=raw=>{JSON.parse(raw);return JSON.parse(raw.replace(/"(?:\\[\s\S]|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g,x=>/^-?\d{16,}$/.test(x)?JSON.stringify(x):x));};
const sameScope=s=>['environment','storeId','appId','shopId','appShopId','revision'].every(k=>s[k]===scope[k]);
let master,key;
try{
 const p=query("SELECT EXISTS(SELECT 1 FROM pitacco_private.food99_intake_pilots WHERE store_id=$1::uuid AND enabled) AS pilot,EXISTS(SELECT 1 FROM pitacco_99food_sandbox.account WHERE store_id=$1::uuid AND app_id=$2 AND shop_id=$3 AND app_shop_id=$4 AND revision=$5 AND enabled) AS receiver,COALESCE((SELECT expiration_raw-floor(extract(epoch FROM now())) FROM pitacco_99food_sandbox.token_cache WHERE store_id=$1::uuid AND revision=$5),0) AS token_seconds,(SELECT count(*) FROM pitacco_99food_sandbox.token_gate g WHERE g.app_id=$2 AND g.reserved_until>clock_timestamp() AND NOT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.token_cache t WHERE t.store_id=$1::uuid AND t.revision=$5 AND g.operation IN ('get','refresh') AND t.upkeep_confirmed_lease IS NOT NULL AND g.reserved_until=t.upkeep_confirmed_lease AND t.upkeep_confirmed_at IS NOT NULL AND t.updated_at=t.upkeep_confirmed_at)) AS reservations,(SELECT count(*) FROM pitacco_99food_sandbox.token_gate WHERE app_id=$2 AND reserved_until>clock_timestamp()) AS auth_reservations,(SELECT count(*) FROM pitacco_99food_sandbox.inbox i JOIN pitacco_private.food99_intake_pilots ip ON ip.store_id=i.store_id AND ip.enabled AND i.id>ip.baseline_id WHERE i.store_id=$1::uuid AND i.app_id=$2 AND i.app_shop_id=$4 AND i.revision=$5 AND i.event_type IN ('orderNew','orderCancel') AND i.disposition='quarantined' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_intake_results r WHERE r.store_id=i.store_id AND r.inbox_id=i.id)) AS pending_events,pitacco_private.control_store_order_gate($1::uuid)->>'orders_blocked' AS blocked,pitacco_private.control_store_order_gate($1::uuid)->>'plan_access' AS plan_access,EXISTS(SELECT 1 FROM public.print_devices WHERE store_id=$1::uuid) AS printer,EXISTS(SELECT 1 FROM pitacco_private.device_print_routes WHERE store_id=$1::uuid AND enabled) AS print_routes,EXISTS(SELECT 1 FROM pitacco_private.merchant_push_devices WHERE store_id=$1::uuid AND expires_at>now()) AS push_devices",scopeParams)[0];
 if(mode==='--check'){console.log('99FOOD_INTAKE_PREFLIGHT',JSON.stringify(p));console.log('SEM_POST_SEM_GRAVACAO');}
 else if(!p?.pilot||!p.receiver||p.blocked!=='false'||p.plan_access!=='ready'||p.printer||p.print_routes||p.push_devices){console.log('INTAKE_BLOQUEADO');}
 else if(Number(p.token_seconds)<120||Number(p.reservations)!==0){console.log('TOKEN_OU_RESERVA_AGUARDANDO');}
 else {
  // One bounded event, selected only after the explicitly recorded baseline.
  const rows=query("SELECT i.id::text,i.store_id::text,i.app_id,i.app_shop_id,i.revision,i.digest,i.event_type,i.event_timestamp,i.payload_cipher,i.disposition FROM pitacco_99food_sandbox.inbox i JOIN pitacco_private.food99_intake_pilots p ON p.store_id=i.store_id AND p.enabled AND i.id>p.baseline_id WHERE i.store_id=$1::uuid AND i.app_id=$2 AND i.app_shop_id=$4 AND i.revision=$5 AND i.event_type IN ('orderNew','orderCancel') AND i.disposition='quarantined' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_intake_results r WHERE r.store_id=i.store_id AND r.inbox_id=i.id) ORDER BY i.id LIMIT 1",scopeParams);
  if(!rows.length){console.log('FILA_INTAKE_VAZIA');}
  else{
   const {buildImportPreviewV3}=await import(pathToFileURL(stage+'/99food-import-v3.mjs').href);
   const {receiptAdapter}=await import(pathToFileURL(stage+'/99food-receipt-adapter.mjs').href);
   const {validateValues}=await import(pathToFileURL(stage+'/99food-values-v8.mjs').href);
   const a=getAccount();
   const raw=docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],'');
   master=Buffer.from(raw,'base64');if(master.length!==32||master.toString('base64')!==raw)throw Error('invalid_master_key');
   key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));master.fill(0);
   const open=(s,purpose,extra)=>{
    const b=Buffer.from(s,'base64url');if(b.length<29)throw Error('invalid_cipher');
    const d=createDecipheriv('aes-256-gcm',key,b.subarray(0,12));
    d.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,purpose,extra])));
    d.setAuthTag(b.subarray(-16));const plain=Buffer.concat([d.update(b.subarray(12,-16)),d.final()]);
    try{return plain.toString('utf8')}finally{plain.fill(0);}
   };
   const transport=createSandboxTransport({getToken:async s=>{
    if(!sameScope(s))throw Error('scope_mismatch');
    const row=getAccount();if(String(row.expiration_raw)!==String(a.expiration_raw)||row.token_cipher!==a.token_cipher)throw Error('token_changed');
    return {...s,expiration:Number(row.expiration_raw),token:open(row.token_cipher,'auth-token',String(row.expiration_raw))};
   }});
   const event=rows[0];
   const processor=event.event_type==='orderCancel'?processSandboxCancellation:processSandboxNewOrder;
   const result=await processor({pilotScope:scope,event},{
    enabled:true,buildImportPreviewV3,receiptAdapter,validateValues,detail:transport.detail,
    decryptEvent:async(s,e)=>{if(!sameScope(s))throw Error('scope_mismatch');let d=exact(open(e.payload_cipher,'event',e.digest));return typeof d==='string'?exact(d):d;},
    findExisting:async s=>{
     if(!sameScope(s))throw Error('scope_mismatch');
     const found=query("SELECT id::text,source,request_id::text,receipt->>'external_order_id' AS external_id,receipt->'provider_sandbox' AS sandbox FROM public.orders WHERE store_id=$1::uuid AND (request_id=$2::uuid OR (source='99food' AND receipt->>'external_order_id'=$3)) LIMIT 2",[s.storeId,sandboxRequestId(s),s.orderId]);
     return !found.length?'none':found.length===1&&found[0].source==='99food'&&found[0].request_id===sandboxRequestId(s)&&found[0].external_id===s.orderId&&found[0].sandbox===true?'matching':'review';
    },
    loadLocal:async(s,requestId)=>{
     if(!sameScope(s))throw Error('scope_mismatch');
     const found=query("SELECT id::text,store_id::text,source,request_id::text,status,preparation_status,receipt FROM public.orders WHERE store_id=$1::uuid AND source='99food' AND request_id=$2::uuid AND receipt->>'external_order_id'=$3 LIMIT 2",[s.storeId,requestId,s.orderId]);
     return found.length===1?found[0]:null;
    },
    commitCancellation:async({scope:s,eventId,digest,localId,requestId,expectedStatus,providerStatus})=>{
     if(!sameScope(s))throw Error('scope_mismatch');
     return query("SELECT pitacco_private.food99_reconcile_cancel_event($1::uuid,$2,$3,$4,$5::integer,$6::bigint,$7,$8::uuid,$9::uuid,$10,$11::integer,$12::integer) AS result",[...scopeParams,eventId,digest,localId,requestId,s.orderId,expectedStatus,providerStatus])[0]?.result;
    },
    admit:async({scope:s,eventId,digest,order,commissionBaseCents})=>{
     if(!sameScope(s))throw Error('scope_mismatch');
     const encoded=Buffer.from(JSON.stringify(order.receipt)).toString('base64');
     return query("SELECT pitacco_private.food99_admit_event($1::uuid,$2,$3,$4,$5::integer,$6::bigint,$7,$8::uuid,convert_from(decode($9,'base64'),'UTF8')::jsonb,$10::bigint) AS result",[...scopeParams,eventId,digest,order.request_id,encoded,commissionBaseCents])[0]?.result;
    }
   });
   // Only a verified insertion writes the result atomically. Other outcomes
   // are recorded by the private scoped result function; never mutate inbox.
   if(result.status!=='admitted'){
    if(query("SELECT pitacco_private.food99_record_intake_result($1::uuid,$2::bigint,$3,$4) AS ok",[scope.storeId,event.id,event.digest,result.status])[0]?.ok!==true)throw Error('intake_result_unconfirmed');
   }
   console.log('99FOOD_INTAKE_RESULT',result.status);
  }
 }
}catch(e){console.error('99FOOD_INTAKE_BLOQUEADO',/^[a-z_]{1,80}$/.test(e?.message||'')?e.message:'internal_failure');process.exitCode=1;}
finally{master?.fill(0);key?.fill(0);}
