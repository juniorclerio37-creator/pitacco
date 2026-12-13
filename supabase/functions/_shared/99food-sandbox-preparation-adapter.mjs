// Private worker adapter for the enrolled sandbox, using the existing VPS
// account/token_cache and private journal. Not an HTTP endpoint. The caller
// supplies a dedicated DB connection and trusted server authorization check.
// Legacy filesystem action journals must be reconciled before enabling it.
import {createDecipheriv,hkdfSync,createHash} from 'node:crypto';
import {Buffer} from 'node:buffer';
import {sandboxRequestId} from './99food-sandbox-admission-plan.mjs';
import {createSandboxTransport} from './99food-sandbox-transport.mjs';
const fail=code=>{throw Error(code)};
const keys=['environment','storeId','appId','shopId','appShopId','revision'];
const scopeValues=s=>[s.storeId,s.appId,s.shopId,s.appShopId,s.revision];
const accountSql="SELECT a.store_id::text AS store_id,a.app_id::text AS app_id,a.shop_id::text AS shop_id,a.app_shop_id::text AS app_shop_id,a.revision,t.token_cipher,t.expiration_raw FROM pitacco_99food_sandbox.account a JOIN pitacco_99food_sandbox.token_cache t USING(store_id,revision) WHERE a.store_id=$1::uuid AND a.app_id=$2 AND a.shop_id=$3 AND a.app_shop_id=$4 AND a.revision=$5 AND a.enabled AND EXISTS(SELECT 1 FROM pitacco_99food_sandbox.enrollment e WHERE e.store_id=a.store_id) AND NOT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.token_gate g WHERE g.app_id=a.app_id AND g.reserved_until>clock_timestamp() AND NOT COALESCE((g.operation IN ('get','refresh') AND t.upkeep_confirmed_lease IS NOT NULL AND g.reserved_until=t.upkeep_confirmed_lease AND t.upkeep_confirmed_at IS NOT NULL AND t.updated_at=t.upkeep_confirmed_at),false)) AND pitacco_private.control_store_order_gate(a.store_id)->>'orders_blocked'='false' AND pitacco_private.control_store_order_gate(a.store_id)->>'plan_access'='ready' LIMIT 2";
// Same scoped encrypted cache reader for preparation, PIN and staged logistics.
export function createSandboxCredentialReader({query,pilotScope,getMasterKey}){
 if(pilotScope?.environment!=='sandbox'||typeof query!=='function'||typeof getMasterKey!=='function')fail('worker_disabled');
 const check=s=>{if(!keys.every(k=>s?.[k]===pilotScope[k]))fail('pilot_scope_mismatch');return sandboxRequestId(s)};
 const rows=async(q,p)=>(await query(q,p)).rows;
 const readAccount=async s=>{check(s);const a=await rows(accountSql,scopeValues(s));if(a.length!==1)fail('sandbox_account_or_token_unavailable');return a[0]};
 const getToken=async s=>{
  const a=await readAccount(s);
  if(a.store_id!==s.storeId||a.app_id!==s.appId||a.shop_id!==s.shopId||a.app_shop_id!==s.appShopId||Number(a.revision)!==s.revision)fail('account_scope_mismatch');
  const expiration=Number(a.expiration_raw);if(!Number.isSafeInteger(expiration)||expiration<=Date.now()/1000+30)fail('token_expired');
  let master,key,plain;
  try{
   const raw=await getMasterKey();if(typeof raw!=='string')fail('master_key_unavailable');
   master=Buffer.from(raw,'base64');if(master.length!==32||master.toString('base64')!==raw)fail('invalid_master_key');
   key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));
   const b=Buffer.from(a.token_cipher,'base64url');if(b.length<29)fail('invalid_ciphertext');
   const d=createDecipheriv('aes-256-gcm',key,b.subarray(0,12));
   d.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',s.storeId,s.appId,s.appShopId,s.revision,'auth-token',String(expiration)])));
   d.setAuthTag(b.subarray(-16));plain=Buffer.concat([d.update(b.subarray(12,-16)),d.final()]);
   return {...s,token:plain.toString('utf8'),expiration,cacheFingerprint:createHash('md5').update(a.token_cipher).digest('hex')};
  }catch{fail('token_decryption_failed')}finally{master?.fill(0);key?.fill(0);plain?.fill(0);}
 };
 return {check,rows,readAccount,getToken};
}
export function createSandboxPreparationAdapter({query,pilotScope,enabled=false,getMasterKey,authorize,legacyJournalExists,fetchImpl,courierDeliveryId=null}){
 if(enabled!==true||pilotScope?.environment!=='sandbox'||![query,getMasterKey,authorize,legacyJournalExists].every(x=>typeof x==='function'))fail('worker_disabled');
 if(courierDeliveryId!==null&&(typeof courierDeliveryId!=='string'||!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(courierDeliveryId)))fail('invalid_delivery');
 const {check,rows,readAccount,getToken}=createSandboxCredentialReader({query,pilotScope,getMasterKey});
 const transport=createSandboxTransport({getToken,...(fetchImpl?{fetchImpl}:{})});
 // The courier POST uses only the credential bound to its successful
 // reservation. A new database read between reserve and POST could fail
 // without sending a PIN, leaving a misleading uncertain journal.
 let reservedCourierToken=null;
 const courierTransport=createSandboxTransport({getToken:async s=>{
  check(s);
  if(!reservedCourierToken||reservedCourierToken.orderId!==s.orderId)fail('reserved_token_missing');
  return reservedCourierToken;
 },...(fetchImpl?{fetchImpl}:{})});
 const permitted=async input=>{check(input.scope);if(!(courierDeliveryId?input.action==='verify_code':['confirm','ready','cancel'].includes(input.action))||await authorize({...input,deliveryId:courierDeliveryId})!==true)fail('not_authorized')};
 return {
  async authorizeAndLoad(input){
   await permitted(input);await readAccount(input.scope);
   const result=await rows("SELECT id::text,store_id::text,source,request_id::text,status,preparation_status,receipt FROM public.orders WHERE id=$1::uuid AND store_id=$2::uuid AND source='99food' AND request_id=$3::uuid AND receipt->>'external_order_id'=$4 LIMIT 2",[input.localId,input.scope.storeId,check(input.scope),input.scope.orderId]);
   if(result.length!==1)fail('order_not_found');return result[0];
  },
  detail:transport.detail,
  async send(s,plan){
   if(!courierDeliveryId)return transport.send(s,plan);
   try{return await courierTransport.send(s,plan)}finally{reservedCourierToken=null;}
  },
  async beforeAutomaticSend(input){
   if(input.actorId!==null||input.action!=='confirm')return false;
   await permitted(input);await readAccount(input.scope);return true;
  },
  async reserve(input){
   await permitted(input);
   try{await readAccount(input.scope);}
   catch(e){
    if(courierDeliveryId&&e?.message==='sandbox_account_or_token_unavailable'){const rejected=Error('99FOOD_TOKEN_UNAVAILABLE');rejected.code='55000';throw rejected;}
    throw e;
   }
   if(input.expectedLocalState!==input.expectedProviderState)fail('provider_state_conflict');
   // Existing VPS scripts use filesystem reservations; never resend one.
   if(await legacyJournalExists(input)!==false)return {acquired:false};
   if(courierDeliveryId){
    let credential;
    try{credential=await getToken(input.scope);}
    catch(e){
     if(['sandbox_account_or_token_unavailable','token_expired'].includes(e?.message)){const rejected=Error('99FOOD_TOKEN_UNAVAILABLE');rejected.code='55000';throw rejected;}
     throw e;
    }
    const a=await rows("SELECT pitacco_private.food99_reserve_delivery_code_bound($1::uuid,$2::uuid,$3::uuid,$4,$5::uuid,$6::uuid,$7::integer,$8,$9,$10,$11::integer,$12,$13::bigint) AS result",[input.scope.storeId,input.localId,check(input.scope),input.scope.orderId,input.actorId,courierDeliveryId,input.expectedProviderState,input.scope.appId,input.scope.shopId,input.scope.appShopId,input.scope.revision,credential.cacheFingerprint,credential.expiration]);
    const result=a[0]?.result;
    if(result?.token_unavailable===true){const e=Error('99FOOD_TOKEN_UNAVAILABLE');e.code='55000';throw e;}
    if(result?.id)reservedCourierToken=credential;
    return {acquired:!!result?.id,id:result?.id??null};
   }
   const a=await rows('SELECT pitacco_private.food99_reserve_action($1::uuid,$2::uuid,$3::uuid,$4,$5::uuid,$6,$7::integer)::text AS id',[input.scope.storeId,input.localId,check(input.scope),input.scope.orderId,input.actorId,input.action,input.expectedProviderState]);
   return {acquired:!!a[0]?.id,id:a[0]?.id??null};
  },
  async record(input){
   check(input.scope);
   const r=await rows('SELECT pitacco_private.food99_record_action($1::uuid,$2,$3::integer,$4::integer) AS ok',[input.reservationId,input.state,input.state==='api_acknowledged'?0:input.providerErrno??null,input.providerStatus??null]);
   if(r[0]?.ok!==true)fail('journal_record_failed');
  },
  async rejectInvalidCode(input){
   check(input.scope);if(!courierDeliveryId||input.action!=='verify_code')return false;
   const r=await rows('SELECT pitacco_private.food99_record_invalid_code($1::uuid,$2::integer,$3::integer) AS ok',[input.reservationId,input.providerErrno,input.providerStatus]);
   return r[0]?.ok===true;
  },
  async commit(input){
   await permitted({...input,phase:'commit'});await readAccount(input.scope);
   if(courierDeliveryId){
    const r=await rows('SELECT pitacco_private.food99_commit_delivery_code($1::uuid,$2::uuid,$3::integer) AS ok',[input.reservationId,courierDeliveryId,input.providerStatus]);
    return r[0]?.ok===true;
   }
   if(input.action==='cancel'){
    const r=await rows('SELECT pitacco_private.food99_commit_merchant_cancel($1::uuid,$2::integer) AS ok',[input.reservationId,input.providerStatus]);
    return r[0]?.ok===true;
   }
   const r=await rows('SELECT pitacco_private.food99_commit_preparation($1::uuid,$2::integer) AS ok',[input.reservationId,input.providerStatus]);
   return r[0]?.ok===true;
  }
 };
}
