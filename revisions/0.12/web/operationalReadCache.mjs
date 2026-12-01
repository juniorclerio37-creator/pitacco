// Short-lived, in-memory cache for low-frequency store settings only.
// Each Operations effect owns one instance; no cross-tenant or disk persistence.
export function createOperationalReadCache({ttl=30000,clock=Date.now}={}){
 const entries=new Map();
 return async function read(key,generation,load){
  const prior=entries.get(key);
  if(prior?.generation===generation&&clock()-prior.at<ttl)return prior.result;
  const result=await load();
  if(!result?.error&&result?.data!=null)entries.set(key,{generation,at:clock(),result});
  return result;
 };
}
