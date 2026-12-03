const uuid=s=>typeof s==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(s);
async function revoke(client,state){
 if(!uuid(state?.deviceId)||!uuid(state?.registrationId))return;
 const {error}=await client.rpc('pitacco_unregister_merchant_push',{p_device:state.deviceId,p_registration:state.registrationId});
 if(error)throw error;
}
export async function clearMobilePush(client,call){
 const old=await call('pushClear');
 await revoke(client,old);
}
export async function registerMobilePush({client,call,storeId,userId,isActive}){
 if(!isActive()||!uuid(storeId)||!uuid(userId))throw Error('Sessão indisponível');
 const current=await call('pushState');
 if(current?.registrationId&&(current.storeId!==storeId||current.userId!==userId)){
  await clearMobilePush(client,call);
 }
 if(!isActive())throw Error('Sessão alterada');
 const permission=await client.rpc('is_store_manager',{s:storeId});
 if(permission.error||permission.data!==true||!isActive())throw Error('Acesso não confirmado');
 const prepared=await call('pushPrepare',{storeId,userId});
 if(!isActive())throw Error('Sessão alterada');
 if(!uuid(prepared?.nonce)||!uuid(prepared?.deviceId)||typeof prepared.token!=='string')throw Error('Registro indisponível');
 const {data,error}=await client.rpc('pitacco_register_merchant_push',{p_store:storeId,p_device:prepared.deviceId,p_token:prepared.token});
 if(error)throw error;
 const registration={deviceId:prepared.deviceId,registrationId:data?.registration_id};
 try{
  if(!isActive()||!uuid(registration.registrationId)||!Number.isSafeInteger(data?.expires_ms))throw Error('Registro indisponível');
  return await call('pushActivate',{storeId,userId,nonce:prepared.nonce,registrationId:registration.registrationId,expiresMs:data.expires_ms});
 }catch(e){
  await revoke(client,registration).catch(()=>{});
  throw e;
 }
}
