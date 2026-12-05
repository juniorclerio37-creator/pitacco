// Server-only, sandbox-only OAuth primitives. Not a deployed endpoint.
// Caller must bind state to a live authorized merchant session, store and platform revision,
// atomically consume it before exchanging a code, and seal the returned fields in the existing vault.
export const MP_REDIRECT_URI='https://app.pitacco.com.br/oauth/mercado-pago/callback';
const AUTH='https://auth.mercadopago.com/authorization';
const TOKEN='https://api.mercadopago.com/oauth/token';
const enc=new TextEncoder();
const b64url=bytes=>btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');
const random=()=>b64url(crypto.getRandomValues(new Uint8Array(32)));
const digest=async value=>b64url(await crypto.subtle.digest('SHA-256',enc.encode(value)));
const opaque=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{43}$/.test(v);
const clientId=v=>typeof v==='string'&&/^\d{1,30}$/.test(v);
const token=v=>typeof v==='string'&&v.length>0&&v.length<=4096&&!/\s/.test(v);
export async function hashMercadoPagoState(state){
 if(!opaque(state))throw Error('invalid_state');
 return digest(state);
}
export async function prepareMercadoPagoSandboxAuthorization({client_id}){
 if(!clientId(client_id))throw Error('invalid_client_id');
 const state=random(),verifier=random(),challenge=await digest(verifier);
 const url=new URL(AUTH);
 url.search=new URLSearchParams({client_id,response_type:'code',platform_id:'mp',state,redirect_uri:MP_REDIRECT_URI,code_challenge:challenge,code_challenge_method:'S256'}).toString();
 return {authorization_url:url.href,state_hash:await hashMercadoPagoState(state),verifier,expires_in_seconds:600};
}
function validateSandboxToken(body,now){
 if(!body||body.live_mode!==false||typeof body.token_type!=='string'||body.token_type.toLowerCase()!=='bearer'||!token(body.access_token)||!token(body.refresh_token)||!Number.isSafeInteger(body.expires_in)||body.expires_in<=0||body.expires_in>31536000||!Number.isSafeInteger(now)||now<0||!Number.isSafeInteger(now+body.expires_in*1000))throw Error('invalid_token_response');
 const uid=typeof body.user_id==='number'&&Number.isSafeInteger(body.user_id)?String(body.user_id):body.user_id;
 if(!clientId(uid)||/^0+$/.test(uid))throw Error('invalid_token_response');
 const scopes=new Set(typeof body.scope==='string'?body.scope.split(/\s+/):[]);
 if(!['read','write','offline_access'].every(s=>scopes.has(s)))throw Error('insufficient_scope');
 return {access_token:body.access_token,refresh_token:body.refresh_token,merchant_user_id:uid,expires_at:new Date(now+body.expires_in*1000).toISOString(),scope:'read write offline_access',live_mode:'false'};
}
export async function exchangeMercadoPagoSandboxCode({client_id,client_secret,code,verifier},{fetcher=fetch,now=Date.now()}={}){
 if(!clientId(client_id)||!token(client_secret)||!token(code)||!opaque(verifier))throw Error('invalid_oauth_input');
 let response;
 try{
  response=await fetcher(TOKEN,{method:'POST',headers:{'content-type':'application/json',accept:'application/json'},body:JSON.stringify({client_id,client_secret,code,grant_type:'authorization_code',redirect_uri:MP_REDIRECT_URI,code_verifier:verifier,test_token:true}),redirect:'error',signal:AbortSignal.timeout(10000)});
 }catch{throw Error('oauth_exchange_unavailable')}
 if(!response.ok)throw Error('oauth_exchange_rejected');
 let body;try{body=await response.json()}catch{throw Error('invalid_token_response')}
 return validateSandboxToken(body,now);
}
