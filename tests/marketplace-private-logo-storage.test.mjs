import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto,createHash} from 'node:crypto';
import {createPrivateLogoStorage,MARKETPLACE_LOGO_BUCKET} from '../infra/multilojas/private-logo-storage.mjs';
const bytes=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jUe0AAAAASUVORK5CYII=','base64');
const sha256=createHash('sha256').update(bytes).digest('hex');
const storeId='d4090000-0000-4000-8000-000000000001',connectionId='d4090000-0000-4000-8000-000000000002';
const path='marketplace-logos/'+storeId+'/'+connectionId+'/'+sha256;
const scope={storeId,connectionId,sha256,path,mime:'image/png',bytes};
function fixture(){
 const files=new Map(),calls=[];
 const storage=createPrivateLogoStorage({storage:{from(name){
  assert.equal(name,MARKETPLACE_LOGO_BUCKET);
  return {
   async upload(p,body,opts){calls.push(['upload',p]);assert.equal(opts.upsert,false);assert.equal(opts.contentType,'image/png');if(files.has(p))return {error:{message:'exists'}};files.set(p,new Uint8Array(body));return {data:{path:p}}},
   async download(p){calls.push(['download',p]);return files.has(p)?{data:new Blob([files.get(p)],{type:'image/png'})}:{error:{message:'missing'}}}
  };
 }}},webcrypto);
 return {storage,files,calls};
}
test('immutable upload verifies persisted bytes, repeat never overwrites',async()=>{
 const {storage,files,calls}=fixture();
 assert.deepEqual(await storage.putImmutable(scope),{verified:true,path,sha256});
 assert.deepEqual(await storage.putImmutable(scope),{verified:true,path,sha256});
 assert.equal(files.size,1);
 assert.deepEqual(Buffer.from((await storage.readVerified(scope)).bytes),bytes);
 assert.equal(calls.filter(x=>x[0]==='upload').length,2);
});
test('wrong scope, forged path or digest cannot upload',async()=>{
 const {storage,calls}=fixture();
 for(const change of [{storeId:'../bad'},{connectionId:storeId},{path:'other'},{sha256:'a'.repeat(64)},{mime:'image/jpeg'}])await assert.rejects(storage.putImmutable({...scope,...change}));
 assert.equal(calls.length,0);
});
test('missing or changed object never confirms storage, no fallback across accounts',async()=>{
 const {storage,files}=fixture();
 await assert.rejects(storage.readVerified(scope),/logo_unavailable/);
 const bad=new Uint8Array(bytes);bad[bad.length-1]^=1;files.set(path,bad);
 await assert.rejects(storage.putImmutable(scope),/logo_integrity_failure/);
 await assert.rejects(storage.readVerified({...scope,connectionId:storeId}),/logo_unavailable/);
});
