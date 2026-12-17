// Server-only adapter for a dedicated private Supabase Storage bucket.
// Never construct with a browser client. This module does NOT create a bucket,
// expose an endpoint, grant permissions, or authorize a user or order.
export const MARKETPLACE_LOGO_BUCKET='pitacco-marketplace-logos';
const MAX=5*1024*1024;
const uuid=/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const digest=/^[a-f0-9]{64}$/;
function objectPath({storeId,connectionId,sha256}){
 if(!uuid.test(storeId||'')||!uuid.test(connectionId||'')||!digest.test(sha256||''))throw Error('invalid_logo_scope');
 return 'marketplace-logos/'+storeId+'/'+connectionId+'/'+sha256;
}
function png(bytes){
 return bytes instanceof Uint8Array&&bytes.length>=24&&bytes.length<=MAX&&
 [137,80,78,71,13,10,26,10].every((v,i)=>bytes[i]===v)&&
 bytes[12]===73&&bytes[13]===72&&bytes[14]===68&&bytes[15]===82;
}
async function checksum(bytes,cryptoApi){
 return Array.from(new Uint8Array(await cryptoApi.subtle.digest('SHA-256',bytes)),x=>x.toString(16).padStart(2,'0')).join('');
}
export function createPrivateLogoStorage(serverClient,cryptoApi=globalThis.crypto){
 if(!serverClient?.storage||!cryptoApi?.subtle)throw Error('storage_unavailable');
 const bucket=serverClient.storage.from(MARKETPLACE_LOGO_BUCKET);
 async function readVerified(scope){
  const path=objectPath(scope);
  const {data,error}=await bucket.download(path);
  if(error||!data||typeof data.arrayBuffer!=='function'||!Number.isSafeInteger(data.size)||data.size<24||data.size>MAX)throw Error('logo_unavailable');
  const bytes=new Uint8Array(await data.arrayBuffer());
  if(bytes.length!==data.size||!png(bytes)||await checksum(bytes,cryptoApi)!==scope.sha256)throw Error('logo_integrity_failure');
  return {path,sha256:scope.sha256,mime:'image/png',bytes};
 }
 return {
  // Only invoke after checking live actor/connection authorization.
  async putImmutable(scope){
   const path=objectPath(scope);
   if(scope.path!==path||scope.mime!=='image/png'||!png(scope.bytes))throw Error('invalid_logo_asset');
   const bytes=new Uint8Array(scope.bytes);
   if(await checksum(bytes,cryptoApi)!==scope.sha256)throw Error('logo_integrity_failure');
   // Never overwrite. A retry may find the same immutable object already
   // stored; accept only after downloading and independently verifying it.
   await bucket.upload(path,bytes,{contentType:'image/png',upsert:false});
   const saved=await readVerified(scope);
   return {verified:true,path:saved.path,sha256:saved.sha256};
  },
  // Caller must first resolve the authorized order's immutable brand revision.
  // No path or URL supplied by a browser or provider payload is accepted.
  readVerified
 };
}
