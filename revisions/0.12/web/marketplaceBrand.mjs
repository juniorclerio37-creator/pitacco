// Client-side preparation only. The server must authorize the connection,
// independently decode/re-encode raster uploads and compute the stored digest.
const uuid=/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const digestPattern=/^[a-f0-9]{64}$/;
export const MARKETPLACE_LOGO_MAX=5*1024*1024;
const types=new Set(['image/png','image/jpeg','image/webp']);
export function marketplaceBrandName(value){
 if(typeof value!=='string'||/[\x00-\x1f\x7f-\x9f]/.test(value))throw Error('Nome comercial inválido.');
 const name=value.normalize('NFC').trim().replace(/ +/g,' ');
 if(!name||[...name].length>200)throw Error('Informe um nome comercial de até 200 caracteres.');
 return name;
}
export function marketplaceLogoPath(storeId,connectionId,sha){
 if(typeof storeId!=='string'||typeof connectionId!=='string'||!uuid.test(storeId)||!uuid.test(connectionId)||typeof sha!=='string'||!digestPattern.test(sha))throw Error('Identidade do logotipo inválida.');
 return 'marketplace-logos/'+storeId.toLowerCase()+'/'+connectionId.toLowerCase()+'/'+sha;
}
export function marketplaceLogoMime(bytes){
 if(!(bytes instanceof Uint8Array))return null;
 const starts=(...prefix)=>prefix.every((value,i)=>bytes[i]===value);
 if(bytes.length>=24&&starts(137,80,78,71,13,10,26,10)&&bytes[12]===73&&bytes[13]===72&&bytes[14]===68&&bytes[15]===82)return 'image/png';
 if(bytes.length>=4&&starts(255,216,255)&&bytes.at(-2)===255&&bytes.at(-1)===217)return 'image/jpeg';
 if(bytes.length>=20&&starts(82,73,70,70)&&bytes[8]===87&&bytes[9]===69&&bytes[10]===66&&bytes[11]===80)return 'image/webp';
 return null;
}
export async function prepareMarketplaceLogo(file,cryptoApi=globalThis.crypto){
 if(!file||!types.has(file.type)||!Number.isSafeInteger(file.size)||file.size<1||file.size>MARKETPLACE_LOGO_MAX||typeof file.arrayBuffer!=='function')throw Error('Escolha JPG, PNG ou WebP de até 5 MB.');
 const bytes=new Uint8Array(await file.arrayBuffer());
 if(bytes.length!==file.size||marketplaceLogoMime(bytes)!==file.type)throw Error('O arquivo não corresponde ao formato de imagem informado.');
 if(!cryptoApi?.subtle)throw Error('Não foi possível verificar a imagem neste dispositivo.');
 const digest=new Uint8Array(await cryptoApi.subtle.digest('SHA-256',bytes));
 const sha256=Array.from(digest,x=>x.toString(16).padStart(2,'0')).join('');
 return {file,mime:file.type,sha256};
}
export function marketplaceBrandDraft({name,logoAction='keep',preparedLogo=null}){
 if(!['keep','replace','remove'].includes(logoAction))throw Error('Ação de logotipo inválida.');
 if(logoAction==='replace'&&(!preparedLogo||!types.has(preparedLogo.mime)||!digestPattern.test(preparedLogo.sha256)||!preparedLogo.file))throw Error('Selecione um logotipo válido.');
 return {name:marketplaceBrandName(name),logoAction,preparedLogo:logoAction==='replace'?preparedLogo:null};
}
