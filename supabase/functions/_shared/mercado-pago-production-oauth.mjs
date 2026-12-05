// Production token exchange, isolated from the sandbox implementation.
import {MP_REDIRECT_URI} from './mercado-pago-oauth.mjs';
const TOKEN='https://api.mercadopago.com/oauth/token';
const opaque=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{43}$/.test(v);
const clientId=v=>typeof v==='string'&&/^\d{1,30}$/.test(v);
const token=v=>typeof v==='string'&&v.length>0&&v.length<=4096&&!/\s/.test(v);
function validateProductionToken(body,now){
 if(!body||body.live_mode!==true||typeof body.token_type!=='string'||body.token_type.toLowerCase()!=='bearer'||!token(body.access_token)||!body.access_token.startsWith('APP_USR-')||!token(body.refresh_token)||!Number.isSafeInteger(body.expires_in)||body.expires_in<=0||body.expires_in>31536000||!Number.isSafeInteger(now)||now<0||!Number.isSafeInteger(now+body.expires_in*1000))throw Error('invalid_token_response');
 const uid=typeof body.user_id==='number'&&Number.isSafeInteger(body.user_id)?String(body.user_id):body.user_id;
 if(!clientId(uid)||/^0+$/.test(uid))throw Error('invalid_token_response');
 const scopes=new Set(typeof body.scope==='string'?body.scope.split(/\s+/):[]);
 if(!['read','write','offline_access'].every(s=>scopes.has(s)))throw Error('insufficient_scope');
 return {access_token:body.access_token,refresh_token:body.refresh_token,merchant_user_id:uid,expires_at:new Date(now+body.expires_in*1000).toISOString(),scope:'read write offline_access',live_mode:'true'};
}
export async function exchangeMercadoPagoProductionCode({client_id,client_secret,code,verifier},{fetcher=fetch,now=Date.now()}={}){
 if(!clientId(client_id)||!token(client_secret)||!token(code)||!opaque(verifier))throw Error('invalid_oauth_input');
 let response;
 try{
  response=await fetcher(TOKEN,{method:'POST',headers:{'content-type':'application/json',accept:'application/json'},body:JSON.stringify({client_id,client_secret,code,grant_type:'authorization_code',redirect_uri:MP_REDIRECT_URI,code_verifier:verifier,test_token:"false"}),redirect:'error',signal:AbortSignal.timeout(10000)});
 }catch{throw Error('oauth_exchange_unavailable')}
 if(!response.ok)throw Error('oauth_exchange_rejected');
 let body;try{body=await response.json()}catch{throw Error('invalid_token_response')}
 return validateProductionToken(body,now);
}

// Server-only primitive. Caller must hold an exclusive, durable refresh claim for
// the confirmed store and credential revision, and persist BOTH rotated tokens
// atomically before releasing it. Do not retry an ambiguous provider outcome.
// No scheduled task or payment path invokes this primitive yet.
export async function refreshMercadoPagoProductionToken({client_id,client_secret,refresh_token,merchant_user_id},{fetcher=fetch,now=Date.now()}={}){
 if(!clientId(client_id)||!token(client_secret)||!token(refresh_token)||!clientId(merchant_user_id)||/^0+$/.test(merchant_user_id))throw Error('invalid_refresh_input');
 let response;
 try{
  response=await fetcher(TOKEN,{method:'POST',headers:{'content-type':'application/json',accept:'application/json'},body:JSON.stringify({client_id,client_secret,grant_type:'refresh_token',refresh_token}),redirect:'error',signal:AbortSignal.timeout(10000)});
 }catch{throw Error('oauth_refresh_outcome_unknown')}
 if(!response.ok)throw Error(response.status===400||response.status===401?'oauth_refresh_rejected':'oauth_refresh_outcome_unknown');
 let body;try{body=await response.json()}catch{throw Error('oauth_refresh_outcome_unknown')}
 const fields=validateProductionToken(body,now);
 if(fields.merchant_user_id!==merchant_user_id)throw Error('oauth_refresh_identity_mismatch');
 return fields;
}
