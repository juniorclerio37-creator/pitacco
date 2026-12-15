import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto,createHash} from 'node:crypto';
import {saveMarketplaceBrand} from '../infra/multilojas/brand-service.mjs';

const id=n=>'d4090000-0000-4000-8000-'+String(n).padStart(12,'0');
const request={actor:id(1),storeId:id(2),connectionId:id(3),expectedRevision:id(4),name:'Marca A'};
const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jUe0AAAAASUVORK5CYII=','base64');
function fixture(){
 const calls=[];
 const adapter={
  async authorize(scope){calls.push('authorize');return {...scope,revision:scope.expectedRevision,canManage:true,state:'authorized'}},
  async canonicalize(bytes,mime,limits){calls.push('decode');assert.equal(limits.outputMime,'image/png');assert.equal(limits.rejectAnimation,true);return {mime:'image/png',width:1,height:1,bytes:png}},
  async putImmutable(asset){calls.push('store');assert.equal(asset.sha256,createHash('sha256').update(png).digest('hex'));assert.ok(asset.path.startsWith('marketplace-logos/'+request.storeId+'/'+request.connectionId+'/'));return {verified:true,path:asset.path,sha256:asset.sha256}},
  async commit(data){calls.push('commit');assert.equal(data.expectedRevision,request.expectedRevision);return {connectionId:data.connectionId,revision:id(5)}}
 };
 return {calls,adapter};
}
test('authorized replacement canonicalizes, hashes actual bytes, persists then commits',async()=>{
 const {calls,adapter}=fixture();
 const result=await saveMarketplaceBrand({...request,logoAction:'replace',upload:{mime:'image/jpeg',bytes:new Uint8Array([1,2,3])}},adapter,webcrypto);
 assert.deepEqual(result,{connectionId:id(3),revision:id(5)});
 assert.deepEqual(calls,['authorize','decode','store','commit']);
});
test('unauthorized or mismatched scope never decodes or uploads',async()=>{
 for(const change of [{canManage:false},{storeId:id(9)},{connectionId:id(9)},{revision:id(9)},{state:'pending'}]){
  const {calls,adapter}=fixture();
  adapter.authorize=async()=>({...request,revision:request.expectedRevision,state:'authorized',canManage:true,...change});
  await assert.rejects(saveMarketplaceBrand({...request,logoAction:'replace',upload:{mime:'image/png',bytes:png}},adapter,webcrypto),/connection_unavailable/);
  assert.deepEqual(calls,[]);
 }
});
test('storage failure never advances revision; no upload for keep or remove',async()=>{
 const {calls,adapter}=fixture();
 adapter.putImmutable=async()=>({verified:false});
 await assert.rejects(saveMarketplaceBrand({...request,logoAction:'replace',upload:{mime:'image/png',bytes:png}},adapter,webcrypto),/unconfirmed_storage/);
 assert.deepEqual(calls,['authorize','decode']);
 for(const action of ['keep','remove']){
  const f=fixture();
  await saveMarketplaceBrand({...request,logoAction:action},f.adapter,webcrypto);
  assert.deepEqual(f.calls,['authorize','commit']);
 }
});
test('reject invalid decoded dimensions and unconfirmed revision',async()=>{
 const f=fixture();
 f.adapter.canonicalize=async()=>({mime:'image/png',width:100000,height:1,bytes:png});
 await assert.rejects(saveMarketplaceBrand({...request,logoAction:'replace',upload:{mime:'image/png',bytes:png}},f.adapter,webcrypto),/invalid_raster/);
 assert.deepEqual(f.calls,['authorize']);
 f.adapter.commit=async()=>({connectionId:id(99),revision:id(5)});
 await assert.rejects(saveMarketplaceBrand(request,f.adapter,webcrypto),/unconfirmed_revision/);
});
