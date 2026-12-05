// Browser-only pilot flow. Never store authorization codes or access/refresh tokens.
export const MP_CALLBACK='/oauth/mercado-pago/callback';
export const MP_PENDING_KEY='pitacco.mp.oauth.pending.v1';
const ORIGIN='https://app.pitacco.com.br';
const statePattern=/^[A-Za-z0-9_-]{43}$/;
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
export function isMpCallback(location){
 return location.origin===ORIGIN&&[MP_CALLBACK,MP_CALLBACK+'/'].includes(location.pathname);
}
export function prepareMpRedirect(data,storeId,storage,now=Date.now(),environment='sandbox'){
 if(!['sandbox','production'].includes(environment)||data?.environment!==environment||data.expires_in_seconds!==600||!uuid.test(storeId)||typeof data.authorization_url!=='string')throw Error('invalid_authorization');
 const url=new URL(data.authorization_url),q=url.searchParams,state=q.get('state');
 if(url.origin!=='https://auth.mercadopago.com'||url.pathname!=='/authorization'||url.username||url.password||url.hash||q.get('redirect_uri')!==ORIGIN+MP_CALLBACK||q.get('response_type')!=='code'||q.get('code_challenge_method')!=='S256'||!statePattern.test(state||'')||!statePattern.test(q.get('code_challenge')||'')||!Array.from(q.keys()).every(k=>q.getAll(k).length===1))throw Error('invalid_authorization');
 storage.setItem(MP_PENDING_KEY,JSON.stringify({storeId,state,expiresAt:now+600000,...(environment==='production'?{environment}:{})}));
 return url.href;
}
export function takeMpCallback(location,history,storage,now=Date.now()){
 if(!isMpCallback(location))return null;
 const query=new URLSearchParams(location.search);
 // Remove provider data before rendering or initiating any API calls.
 history.replaceState(null,'',location.pathname);
 let pending;
 try{const raw=storage.getItem(MP_PENDING_KEY);storage.removeItem(MP_PENDING_KEY);pending=JSON.parse(raw||'null')}catch{return {error:true}}
 const code=query.get('code'),state=query.get('state');
 if(query.has('error')||query.getAll('code').length!==1||query.getAll('state').length!==1||!pending||![undefined,'sandbox','production'].includes(pending.environment)||!uuid.test(pending.storeId)||!statePattern.test(state||'')||pending.state!==state||!Number.isSafeInteger(pending.expiresAt)||pending.expiresAt<=now||!code||code.length>4096||/\s/.test(code))return {error:true};
 return {storeId:pending.storeId,code,state,...(pending.environment==='production'?{environment:'production'}:{})};
}
export function validMpStatus(s,environment='sandbox'){
 return ['sandbox','production'].includes(environment)&&s?.environment===environment&&s.payments_enabled===false&&s.split_enabled===false&&typeof s.connected==='boolean'&&typeof s.configured==='boolean';
}

export function mpOAuthEndpoint(environment='sandbox'){
 if(environment==='sandbox')return 'integration-mercado-pago-store-oauth';
 if(environment==='production')return 'integration-mercado-pago-production-oauth';
 throw Error('invalid_environment');
}
