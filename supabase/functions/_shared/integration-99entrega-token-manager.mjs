import {get99EntregaToken} from './integration-99entrega-auth.mjs';
// Private per-runtime token manager; no browser storage, no automatic delivery requests.
// The caller must resolve the *current authorized* credential reference on each operation.
export function create99EntregaTokenManager({loadCurrent,fetcher=fetch,now=Date.now,maxEntries=128,storeId=null}){
 if((storeId!==null&&(typeof storeId!=='string'||! /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(storeId)))||typeof loadCurrent!=='function'||!Number.isSafeInteger(maxEntries)||maxEntries<1||maxEntries>1024)throw Error('invalid_token_manager');
 const cache=new Map(),pending=new Map();
 const keyOf=c=>{
  if(c?.provider!=='99entrega'||c.environment!=='sandbox'||c.storeId!==storeId||!Number.isSafeInteger(c.revision)||c.revision<1)throw Error('credential_context_unavailable');
  return JSON.stringify([c.provider,c.environment,c.storeId,c.revision]);
 };
 function remember(key,entry){cache.delete(key);cache.set(key,entry);while(cache.size>maxEntries)cache.delete(cache.keys().next().value);}
 async function get(){
  const current=await loadCurrent();
  const key=keyOf(current);
  const existing=cache.get(key);
  if(existing&&now()<existing.refreshAt){remember(key,existing);return existing.token;}
  if(!pending.has(key)){
   if(pending.size>=maxEntries)throw Error('token_manager_busy');
   const request=(async()=>{
    const token=await get99EntregaToken(current.fields,{fetcher,now});
    // Re-check credential revision after network wait to avoid returning a revoked token.
    if(keyOf(await loadCurrent())!==key)throw Error('credential_changed');
    const remaining=token.expiresAt-now();
    if(remaining<=0)throw Error('token_expired');
    const margin=Math.min(60000,Math.max(1000,Math.floor(remaining/10)));
    remember(key,{token,refreshAt:token.expiresAt-margin});
    return token;
   })();
   pending.set(key,request);
   request.finally(()=>{if(pending.get(key)===request)pending.delete(key)}).catch(()=>{});
  }
  const token=await pending.get(key);
  if(keyOf(await loadCurrent())!==key)throw Error('credential_changed');
  if(token.expiresAt<=now())throw Error('token_expired');
  return token;
 }
 // On HTTP 401, invalidate only the matching token; caller must not blindly replay mutations.
 function invalidate(token){for(const [key,entry] of cache)if(entry.token.accessToken===token)cache.delete(key);}
 return {get,invalidate};
}
