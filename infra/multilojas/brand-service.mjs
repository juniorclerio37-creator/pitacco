// Staged server-side workflow; no HTTP endpoint or production activation.
// The adapter must authenticate the actor from the session, verify the live
// connection, canonicalize using a bounded raster decoder, and commit metadata
// plus the new revision transactionally with a fresh manager/connection check.
const uuid=/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const MAX=5*1024*1024;
const mimeTypes=new Set(['image/png','image/jpeg','image/webp']);
const validId=x=>typeof x==='string'&&uuid.test(x);
export async function saveMarketplaceBrand({actor,storeId,connectionId,expectedRevision,name,logoAction='keep',upload},adapter,cryptoApi=globalThis.crypto){
 if(!validId(actor)||!validId(storeId)||!validId(connectionId)||!validId(expectedRevision))throw Error('invalid_scope');
 if(typeof name!=='string'||!name.trim()||[...name.trim()].length>200||/[\x00-\x1f\x7f-\x9f]/.test(name))throw Error('invalid_name');
 name=name.normalize('NFC').trim().replace(/ +/g,' ');
 if(!['keep','remove','replace'].includes(logoAction))throw Error('invalid_logo_action');
 if(logoAction!=='replace'&&upload!=null)throw Error('unexpected_upload');
 const scope={actor,storeId,connectionId,expectedRevision};
 const authorized=await adapter.authorize(scope);
 if(authorized?.storeId!==storeId||authorized?.connectionId!==connectionId||authorized?.revision!==expectedRevision||authorized?.canManage!==true||!['authorized','paused'].includes(authorized.state))throw Error('connection_unavailable');
 let asset=null;
 if(logoAction==='replace'){
  if(!upload||!mimeTypes.has(upload.mime)||!(upload.bytes instanceof Uint8Array)||upload.bytes.byteLength<1||upload.bytes.byteLength>MAX)throw Error('invalid_upload');
  // Decode and encode again, do not trust client MIME, digest, dimensions or metadata.
  const raster=await adapter.canonicalize(upload.bytes,upload.mime,{maxBytes:MAX,maxPixels:4096*4096,maxDimension:4096,outputMime:'image/png',rejectAnimation:true});
  if(raster?.mime!=='image/png'||!(raster.bytes instanceof Uint8Array)||raster.bytes.byteLength<1||raster.bytes.byteLength>MAX||!Number.isSafeInteger(raster.width)||!Number.isSafeInteger(raster.height)||raster.width<1||raster.height<1||raster.width>4096||raster.height>4096)throw Error('invalid_raster');
  const bytes=new Uint8Array(raster.bytes);
  const sha256=Array.from(new Uint8Array(await cryptoApi.subtle.digest('SHA-256',bytes)),x=>x.toString(16).padStart(2,'0')).join('');
  const path='marketplace-logos/'+storeId+'/'+connectionId+'/'+sha256;
  const stored=await adapter.putImmutable({...scope,path,sha256,mime:'image/png',bytes});
  // A pre-existing object may be reused only after the adapter verifies exact bytes.
  if(stored?.verified!==true||stored.path!==path||stored.sha256!==sha256)throw Error('unconfirmed_storage');
  asset={path,sha256,mime:'image/png',sizeBytes:bytes.byteLength};
 }
 // commit must recheck manager scope, connection status and expected revision
 // under lock. Never remove old objects after a conflict or a brand change.
 const saved=await adapter.commit({...scope,name,logoAction,asset});
 if(saved?.connectionId!==connectionId||!validId(saved.revision)||saved.revision===expectedRevision)throw Error('unconfirmed_revision');
 return {connectionId,revision:saved.revision};
}
