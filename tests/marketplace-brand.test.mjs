import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto,createHash} from 'node:crypto';
import {marketplaceBrandName,marketplaceLogoPath,marketplaceLogoMime,prepareMarketplaceLogo,marketplaceBrandDraft,MARKETPLACE_LOGO_MAX} from '../revisions/0.12/web/marketplaceBrand.mjs';

const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jUe0AAAAASUVORK5CYII=','base64');
const file=(bytes,type='image/png')=>new Blob([bytes],{type});
const a='d4090000-0000-4000-8000-000000000001',b='d4090000-0000-4000-8000-000000000002';
test('brand name validation preserves Unicode and rejects control characters',()=>{
 assert.equal(marketplaceBrandName('  Açaí   Premium  '),'Açaí Premium');
 for(const name of ['',null,'x'.repeat(201),'A\nB','A\u0000B'])assert.throws(()=>marketplaceBrandName(name));
});
test('logo preparation uses actual file signature and content hash',async()=>{
 const result=await prepareMarketplaceLogo(file(png),webcrypto);
 assert.equal(result.sha256,createHash('sha256').update(png).digest('hex'));
 assert.equal(result.mime,'image/png');
 assert.equal(marketplaceLogoMime(new Uint8Array(png)),'image/png');
 await assert.rejects(prepareMarketplaceLogo(file(png,'image/jpeg'),webcrypto));
 await assert.rejects(prepareMarketplaceLogo(file(Buffer.from('<svg/>')),webcrypto));
 await assert.rejects(prepareMarketplaceLogo(file(png,'image/svg+xml'),webcrypto));
 await assert.rejects(prepareMarketplaceLogo(file(new Uint8Array(MARKETPLACE_LOGO_MAX+1)),webcrypto));
 await assert.rejects(prepareMarketplaceLogo(file(new Uint8Array()),webcrypto));
});
test('logo path contains tenant, connection and immutable digest, not file name',()=>{
 const hash='a'.repeat(64);
 assert.equal(marketplaceLogoPath(a,b,hash),'marketplace-logos/'+a+'/'+b+'/'+hash);
 assert.notEqual(marketplaceLogoPath(a,b,hash),marketplaceLogoPath(b,a,hash));
 assert.notEqual(marketplaceLogoPath(a,b,hash),marketplaceLogoPath(a,b,'b'.repeat(64)));
 for(const ids of [['../other',b,hash],[a,'../../',hash],[a,b,'../image.png']])assert.throws(()=>marketplaceLogoPath(...ids));
});
test('saving name alone retains logo; remove and replace are explicit',async()=>{
 const preparedLogo=await prepareMarketplaceLogo(file(png),webcrypto);
 assert.deepEqual(marketplaceBrandDraft({name:'Marca Nova'}),{name:'Marca Nova',logoAction:'keep',preparedLogo:null});
 assert.equal(marketplaceBrandDraft({name:'Marca Nova',logoAction:'replace',preparedLogo}).preparedLogo,preparedLogo);
 assert.equal(marketplaceBrandDraft({name:'Marca Nova',logoAction:'remove',preparedLogo}).preparedLogo,null);
 assert.throws(()=>marketplaceBrandDraft({name:'Marca Nova',logoAction:'replace'}));
 assert.throws(()=>marketplaceBrandDraft({name:'Marca Nova',logoAction:'auto'}));
});
