// Private sandbox worker adapter. No browser, schedule or production enrollment.
import {createSandboxCredentialReader} from './99food-sandbox-preparation-adapter.mjs';
import {createSandboxTransport} from './99food-sandbox-transport.mjs';
import {createSandboxLogisticsTransport} from './99food-sandbox-logistics.mjs';
const fail=x=>{throw Error(x)};
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x);
function identity(c){
 const full=typeof c?.name==='string'?c.name.trim().replace(/\s+/g,' '):'';
 const parts=full.split(' ');
 let phone=typeof c?.phone==='string'?c.phone.replace(/[()\s.-]/g,''):'';
 if(/^\+55\d{10,11}$/.test(phone))phone=phone.slice(3);
 else if(/^55\d{10,11}$/.test(phone))phone=phone.slice(2);
 if(parts.length<2||!/^\d{10,11}$/.test(phone))fail('courier_identity_incomplete');
 return {courier_name:full,courier_first_name:parts[0],courier_last_name:parts.slice(1).join(' '),courier_phone_code:'+55',courier_phone:phone};
}
export function createSandboxDepartureAdapter({query,pilotScope,enabled=false,getMasterKey,legacyJournalExists,intent,fetchImpl}){
 if(enabled!==true||!uuid(intent?.id)||!uuid(intent?.delivery_id)||!uuid(intent?.actor_id)||!uuid(intent?.order_id)||intent.store_id!==pilotScope?.storeId||intent.external_order_id!==pilotScope?.orderId||typeof legacyJournalExists!=='function')fail('departure_adapter_disabled');
 const {check,rows,getToken}=createSandboxCredentialReader({query,pilotScope,getMasterKey});
 const verify=s=>{check(s);if(s.orderId!==intent.external_order_id)fail('departure_scope_mismatch');};
 const verifyInput=x=>{verify(x.scope);if(x.actorId!==intent.actor_id||x.deliveryId!==intent.delivery_id)fail('departure_scope_mismatch');};
 const detailTransport=createSandboxTransport({getToken,...(fetchImpl?{fetchImpl}:{})});
 let reserved=null,loaded=null,reservationId=null;
 const transport=createSandboxLogisticsTransport({enabled:true,getToken:async s=>{verify(s);if(!reserved)fail('reserved_token_missing');return reserved;},...(fetchImpl?{fetchImpl}:{})});
 return {
  async authorizeAndLoad(x){
   verifyInput(x);
   const a=await rows("SELECT pitacco_private.food99_load_departure($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5) AS state",[intent.id,intent.store_id,intent.delivery_id,intent.actor_id,intent.external_order_id]);
   loaded=a[0]?.state;if(!loaded||loaded.order?.id!==intent.order_id)fail('departure_not_authorized');
   loaded={...loaded,courier:{...loaded.courier,provider_info:identity(loaded.courier)}};
   return loaded;
  },
  async detail(s){verify(s);return detailTransport.detail(s);},
  async reserve(x){
   verifyInput(x);
   if(x.expectedProviderStatus!==200||!loaded||reservationId||await legacyJournalExists({scope:x.scope,action:'dispatch'})!==false)return {acquired:false};
   let credential;
   try{credential=await getToken(x.scope);}catch(e){
    if(['sandbox_account_or_token_unavailable','token_expired'].includes(e?.message)){
     const rejected=Error('99FOOD_TOKEN_UNAVAILABLE');rejected.code='55000';throw rejected;
    }
    throw e;
   }
   const a=await rows("SELECT pitacco_private.food99_reserve_departure_bound($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5,$6::integer,$7,$8,$9,$10::integer,$11,$12::bigint) AS result",[x.scope.storeId,intent.id,intent.delivery_id,intent.actor_id,x.scope.orderId,200,x.scope.appId,x.scope.shopId,x.scope.appShopId,x.scope.revision,credential.cacheFingerprint,credential.expiration]);
   const v=a[0]?.result;
   if(v?.token_unavailable===true){const e=Error('99FOOD_TOKEN_UNAVAILABLE');e.code='55000';throw e;}
   if(!uuid(v?.id))return {acquired:false};
   reservationId=v.id;reserved=credential;
   return {acquired:true,id:v.id};
  },
  async send(s,plan){
   verify(s);if(!reservationId||!reserved||plan?.deliveryId!==intent.delivery_id||plan.path!=='/v1/order/selfdelivery/dispatch')fail('dispatch_reservation_required');
   try{return await transport.send(s,plan)}finally{reserved=null;}
  },
  async record(x){
   verifyInput(x);if(x.reservationId!==reservationId||!['api_acknowledged','unconfirmed'].includes(x.state))fail('departure_reservation_mismatch');
   const a=await rows('SELECT pitacco_private.food99_record_action($1::uuid,$2,$3::integer) AS ok',[reservationId,x.state,x.state==='api_acknowledged'?0:null]);if(a[0]?.ok!==true)fail('journal_record_failed');
  },
  async commit(x){
   verifyInput(x);if(x.reservationId!==reservationId||![400,500].includes(x.providerStatus))return false;
   const a=await rows('SELECT pitacco_private.food99_commit_departure($1::uuid,$2::uuid,$3::integer) AS ok',[reservationId,intent.delivery_id,x.providerStatus]);return a[0]?.ok===true;
  }
 };
}
