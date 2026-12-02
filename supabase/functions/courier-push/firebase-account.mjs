// The managed value overrides the legacy environment only when explicitly saved.
// A disabled marker never falls back. A lookup failure fails closed, before claiming jobs.
export async function loadFirebaseAccount(url,serviceKey,legacy,fetcher=fetch){
 if(!url||!serviceKey)throw Error('configuration');
 const r=await fetcher(new URL('/rest/v1/rpc/pitacco_firebase_runtime_account',url),{
  method:'POST',redirect:'error',signal:AbortSignal.timeout(5500),
  headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:'{}'
 });
 if(!r.ok)throw Error('vault');
 const data=await r.json();
 if(data===null)return legacy;
 return data?.enabled===true?data.account:null;
}
