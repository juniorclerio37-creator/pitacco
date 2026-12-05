import {reconcilePilotWebhook} from '../_shared/mercado-pago-pilot-webhook-confirmation.mjs';
import {openCredentials} from '../_shared/integration-credential-crypto.mjs';
import {createProductionPilotPix,readProductionPilotPix,recoverProductionPilotPix} from '../_shared/mercado-pago-pix-production-pilot.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const numeric=v=>typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v);
const origin='https://app.pitacco.com.br';
const safeError=e=>typeof e?.message==='string'&&/^(provider_http_[1-5][0-9]{2}(?:_[0-9]{1,6})?|payment_not_found|payment_outcome_unknown|payment_scope_unconfirmed|confirmed_production_credential_required|invalid_authorized_pilot_attempt|invalid_scope|credential_mismatch|credential_decryption_failed|rpc_rejected|invalid_envelope|invalid_context|invalid_pilot_buyer|attempt_not_recoverable|attempt_not_dispatchable)$/.test(e.message)?e.message:'operation_unconfirmed';
export function createPixPilotHandler({enabled=false,supabaseUrl,publicKey,serviceKey,keyId,masterKey,fetcher=fetch,now=Date.now}){
 return async request=>{
  const cors={'access-control-allow-origin':origin,'access-control-allow-methods':'POST, OPTIONS','access-control-allow-headers':'authorization, apikey, content-type, x-client-info','cache-control':'no-store','vary':'Origin'};
  const reply=(status,data)=>Response.json(data,{status,headers:cors});
  if(request.headers.get('origin')!==origin)return reply(403,{error:'forbidden'});
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  if(!enabled||!supabaseUrl||!publicKey||!serviceKey||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)return reply(503,{error:'pilot_disabled'});
  const auth=request.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]{1,8192}$/.test(auth)||auth==='Bearer '+serviceKey)return reply(401,{error:'authentication_required'});
  if(!/^application\/json(?:;|$)/i.test(request.headers.get('content-type')||''))return reply(415,{error:'invalid_content_type'});
  let input;
  try{
   const reader=request.body?.getReader();if(!reader)throw Error('empty');
   let size=0,chunks=[];while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>8192){await reader.cancel();return reply(413,{error:'too_large'})}chunks.push(value)}
   const bytes=new Uint8Array(size);let off=0;for(const c of chunks){bytes.set(c,off);off+=c.length}input=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
  }catch{return reply(400,{error:'invalid_request'})}
  if(!input||!uuid(input.store_id)||!['status','create','reconcile','retry'].includes(input.action))return reply(400,{error:'invalid_request'});
  const keys=Object.keys(input).sort().join(',');
  if(keys!==(input.action==='create'?'action,amount_cents,confirm,merchant_user_id,payer,store_id':input.action==='retry'?'action,amount_cents,attempt_id,confirm,merchant_user_id,payer,store_id':input.action==='reconcile'?'action,attempt_id,store_id':'action,store_id'))return reply(400,{error:'invalid_request'});
  if(['reconcile','retry'].includes(input.action)&&!uuid(input.attempt_id))return reply(400,{error:'invalid_request'});
  const rpc=async(name,body,user=false)=>{
   const r=await fetcher(new URL('/rest/v1/rpc/'+name,supabaseUrl),{method:'POST',headers:{apikey:user?publicKey:serviceKey,authorization:user?auth:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
   if(!r.ok)throw Error('rpc_rejected');return r.json();
  };
  let scope;try{scope=await rpc('pitacco_mp_production_oauth_authorize',{p_store:input.store_id},true)}catch{return reply(403,{error:'forbidden'})}
  if(!uuid(scope?.actor)||!uuid(scope?.session_id)||scope.store_id!==input.store_id)return reply(403,{error:'forbidden'});
  const ids={p_store:input.store_id,p_actor:scope.actor,p_session:scope.session_id};
  const load=async data=>{
   const a=data?.attempt,e=data?.credential;
   if(!uuid(a?.id)||a.store_id!==input.store_id||!numeric(a.merchant_user_id)||e?.key_id!==keyId||!Number.isSafeInteger(e.revision)||e.revision<1)throw Error('invalid_scope');
   const fields=await openCredentials(e,{provider:'mercado-pago',environment:'production',storeId:input.store_id,revision:e.revision},async()=>masterKey);
   if(fields.merchant_user_id!==a.merchant_user_id||fields.live_mode!=='true'||fields.expires_at!==new Date(data.expires_at).toISOString())throw Error('credential_mismatch');
   return {attempt:a,context:{...fields,store_id:input.store_id,environment:'production',confirmed:true}};
  };
  const record=(a,result)=>rpc('pitacco_mp_pilot_pix_record',{...ids,p_attempt:a.id,p_payment_id:result?.payment_id||null,p_status:result?.status||null,p_amount_cents:100,p_merchant_user_id:a.merchant_user_id});
  try{
   if(input.action==='status'){let status=await rpc('pitacco_mp_pilot_pix_status',{p_store:input.store_id},true);
    // Recover any receipt that arrived before the payment ID was persisted, or whose first processing failed.
    if(status?.ready===true&&numeric(status.payment_id)&&status.dispatch_state==='recorded'){
     try{const result=await reconcilePilotWebhook(status.payment_id,{rpc,keyId,masterKey,fetcher,now});if(result.processed)status=await rpc('pitacco_mp_pilot_pix_status',{p_store:input.store_id},true)}catch{console.warn('[mp-pix-pilot] signed receipt reconciliation deferred')}
    }
    const retry=await rpc('pitacco_mp_pilot_pix_retry_status',{p_store:input.store_id},true);return reply(200,{...status,retry_available:retry===true});}
   if(input.action==='reconcile'){
    const {attempt,context}=await load(await rpc('pitacco_mp_pilot_pix_read_scope',{...ids,p_attempt:input.attempt_id}));
    const result=attempt.payment_id?await readProductionPilotPix(context,attempt,attempt.payment_id,{fetcher,now:now()}):await recoverProductionPilotPix(context,attempt,{fetcher,now:now()});
    const saved=await record(attempt,result);if(saved?.payment_id!==result.payment_id||saved.payment_status!==result.status)throw Error('unconfirmed');
    return reply(200,{...saved,attempt_id:attempt.id,amount_cents:100,environment:'production',...(result.qr_code?{qr_code:result.qr_code,qr_code_base64:result.qr_code_base64}:{})});
   }
   const payer=input.payer;
   if(input.confirm!==true||input.amount_cents!==100||!numeric(input.merchant_user_id)||!payer||Object.keys(payer).sort().join(',')!=='email,identification_number,identification_type'||typeof payer.email!=='string'||payer.email.length>254||!/^\S+@\S+\.\S+$/.test(payer.email)||typeof payer.identification_number!=='string'||!(payer.identification_type==='CPF'?/^\d{11}$/.test(payer.identification_number):payer.identification_type==='CNPJ'&&/^\d{14}$/.test(payer.identification_number)))return reply(400,{error:'explicit_confirmation_required'});
   // Keyed binding avoids storing payer data or a reversible unkeyed CPF digest.
   const hkey=await crypto.subtle.importKey('raw',masterKey,{name:'HMAC',hash:'SHA-256'},false,['sign']);
   const mac=await crypto.subtle.sign('HMAC',hkey,new TextEncoder().encode(JSON.stringify(['pitacco-mp-pix-payer-v1',input.store_id,scope.actor,scope.session_id,payer.email,payer.identification_type,payer.identification_number])));
   const binding=Array.from(new Uint8Array(mac),v=>v.toString(16).padStart(2,'0')).join('');
   if(input.action==='retry'){
    const {attempt,context}=await load(await rpc('pitacco_mp_pilot_pix_read_scope',{...ids,p_attempt:input.attempt_id}));
    if(attempt.merchant_user_id!==input.merchant_user_id)throw Error('invalid_scope');
    try{
     const found=await recoverProductionPilotPix(context,attempt,{fetcher,now:now()});
     const saved=await record(attempt,found);
     if(saved?.payment_id!==found.payment_id||saved.payment_status!==found.status)throw Error('unconfirmed');
     return reply(200,{...found,attempt_id:attempt.id});
    }catch(e){if(e?.message!=='payment_not_found')throw e}
    // SQL reserves the single replay of the same immutable attempt and exact payer.
    // No new reference, payment attempt, or idempotency key is ever allocated here.
    const claimed=await rpc('pitacco_mp_pilot_pix_retry_claim',{...ids,p_attempt:input.attempt_id,p_payer_binding:binding});
    try{
     const loaded=await load(claimed);
     const result=await createProductionPilotPix(loaded.context,loaded.attempt,payer,{fetcher,now:now()});
     const saved=await record(loaded.attempt,result);
     if(saved?.payment_id!==result.payment_id||saved.payment_status!==result.status)throw Error('unconfirmed');
     return reply(200,{...result,attempt_id:attempt.id});
    }catch(e){const reason=safeError(e);console.warn('[mp-pix-pilot] retry '+reason);try{await record(attempt,null)}catch{}return reply(409,{error:'outcome_unconfirmed',reason,attempt_id:attempt.id})}
   }
   const authorized=await rpc('pitacco_mp_pilot_pix_authorize',{p_store:input.store_id,p_merchant_user_id:input.merchant_user_id,p_amount_cents:100,p_confirm:true,p_payer_binding:binding},true);
   if(!uuid(authorized?.attempt_id)||authorized.merchant_user_id!==input.merchant_user_id)throw Error('authorization_unconfirmed');
   const claimed=await rpc('pitacco_mp_pilot_pix_claim',{...ids,p_attempt:authorized.attempt_id,p_payer_binding:binding});
   let result;
   try{
    const {attempt,context}=await load(claimed);
    result=await createProductionPilotPix(context,attempt,payer,{fetcher,now:now()});
    const saved=await record(attempt,result);
    if(saved?.payment_id!==result.payment_id||saved.payment_status!==result.status)throw Error('record_unconfirmed');
    return reply(200,{attempt_id:attempt.id,...result});
   }catch(e){
    const reason=safeError(e);console.warn('[mp-pix-pilot] create '+reason);
    // Never resend automatically after an ambiguous provider or database result.
    try{await record({id:authorized.attempt_id,merchant_user_id:input.merchant_user_id},null)}catch{/* leave claimed for reconciliation */}
    return reply(409,{error:'outcome_unconfirmed',reason,attempt_id:authorized.attempt_id});
   }
  }catch(e){const reason=safeError(e);console.warn('[mp-pix-pilot] '+input.action+' '+reason);return reply(409,{error:'pilot_operation_unconfirmed',reason})}
 };
}
