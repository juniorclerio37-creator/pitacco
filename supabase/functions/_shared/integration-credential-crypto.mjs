// Server-only credential encryption. Master keys are injected by the server, never stored here.
const encoder=new TextEncoder(),decoder=new TextDecoder('utf-8',{fatal:true});
const providerIds=new Set(['99food','99entrega','uber-direct','lalamove','pagbank','mercado-pago','asaas','ifood','ifood-shipping','firebase','sendpulse','whatsapp','google-maps','geoapify','infinitepay','keeta','sms']);
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const keyIdPattern=/^[a-zA-Z0-9_-]{1,64}$/;
const encode=bytes=>btoa(String.fromCharCode(...new Uint8Array(bytes)));
function decode(value,max){
 if(typeof value!=='string'||value.length>Math.ceil(max/3)*4||!/^[A-Za-z0-9+/]+={0,2}$/.test(value))throw Error('invalid_envelope');
 const bytes=Uint8Array.from(atob(value),c=>c.charCodeAt(0));
 if(bytes.length>max||encode(bytes)!==value)throw Error('invalid_envelope');
 return bytes;
}
function associatedData(context,keyId){
 const {provider,environment,storeId,revision}=context||{};
 if(!providerIds.has(provider)||!['sandbox','production'].includes(environment)||!(storeId===null||typeof storeId==='string'&&uuid.test(storeId))||!Number.isSafeInteger(revision)||revision<1||!keyIdPattern.test(keyId))throw Error('invalid_context');
 return encoder.encode(JSON.stringify(['pitacco-integration-v1',provider,environment,storeId,revision,keyId]));
}
async function importKey(raw){
 if(!(raw instanceof Uint8Array)||raw.byteLength!==32)throw Error('invalid_key');
 return crypto.subtle.importKey('raw',raw,'AES-GCM',false,['encrypt','decrypt']);
}
function validateFields(fields){
 if(!fields||Object.getPrototypeOf(fields)!==Object.prototype)throw Error('invalid_fields');
 const entries=Object.entries(fields);
 if(entries.length<1||entries.length>20||entries.some(([k,v])=>!/^[a-zA-Z][a-zA-Z0-9_]{0,63}$/.test(k)||typeof v!=='string'||!v.length||v.length>16000))throw Error('invalid_fields');
 const serialized=encoder.encode(JSON.stringify(fields));
 if(serialized.length>32768)throw Error('invalid_fields');
 return serialized;
}
export async function sealCredentials(fields,context,keyId,rawKey){
 const aad=associatedData(context,keyId),key=await importKey(rawKey),plain=validateFields(fields);
 const iv=crypto.getRandomValues(new Uint8Array(12));
 try{
  const ciphertext=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:aad,tagLength:128},key,plain);
  return {version:1,key_id:keyId,iv:encode(iv),ciphertext:encode(ciphertext)};
 }finally{plain.fill(0)}
}
export async function openCredentials(envelope,context,resolveKey){
 if(envelope?.version!==1||typeof envelope.key_id!=='string')throw Error('invalid_envelope');
 const aad=associatedData(context,envelope.key_id),iv=decode(envelope.iv,12),ciphertext=decode(envelope.ciphertext,32784);
 if(iv.length!==12||ciphertext.length<17)throw Error('invalid_envelope');
 const key=await importKey(await resolveKey(envelope.key_id));
 let plain;
 try{
  plain=new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv,additionalData:aad,tagLength:128},key,ciphertext));
  const fields=JSON.parse(decoder.decode(plain));validateFields(fields).fill(0);return fields;
 }catch{throw Error('credential_decryption_failed')}
 finally{plain?.fill(0)}
}
