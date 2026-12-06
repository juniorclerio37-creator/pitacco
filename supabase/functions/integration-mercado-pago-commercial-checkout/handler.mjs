// Private relay entry point. A trusted storefront gateway must enforce
// rate limits before forwarding. No direct public invocation is accepted.
import {commercialCheckout} from '../_shared/mercado-pago-commercial-checkout.mjs';
const secretPattern=/^[A-Za-z0-9_-]{43,128}$/;
const maxBytes=32768;
function matches(a,b){
 if(typeof a!=='string'||typeof b!=='string'||!secretPattern.test(a)||!secretPattern.test(b)||a.length!==b.length)return false;
 let diff=0;for(let i=0;i<a.length;i++)diff|=a.charCodeAt(i)^b.charCodeAt(i);return diff===0;
}
export function createCommercialCheckoutHandler({enabled=false,relayKey,supabaseUrl,serviceKey,keyId,masterKey,fetcher=fetch,now=Date.now,checkout= commercialCheckout}={}){
 return async request=>{
  const reply=(status,data)=>Response.json(data,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  if(!matches(request.headers.get('x-pitacco-checkout-relay-key'),relayKey))return reply(403,{error:'forbidden'});
  if(!secretPattern.test(relayKey||'')||!supabaseUrl||!serviceKey||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)return reply(503,{error:'checkout_unavailable'});
  if(!/^application\/json(?:;|$)/i.test(request.headers.get('content-type')||''))return reply(415,{error:'invalid_content_type'});
  const declared=request.headers.get('content-length');
  if(declared!==null&&(!/^\d+$/.test(declared)||Number(declared)>maxBytes))return reply(413,{error:'payload_too_large'});
  let input;
  try{
   const reader=request.body?.getReader();if(!reader)throw Error('empty');
   const chunks=[];let size=0;
   try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>maxBytes){await reader.cancel();return reply(413,{error:'payload_too_large'})}chunks.push(value)}}finally{reader.releaseLock()}
   const bytes=new Uint8Array(size);let off=0;for(const chunk of chunks){bytes.set(chunk,off);off+=chunk.length}
   input=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
  }catch{return reply(400,{error:'invalid_request'})}
  if(!input||typeof input!=='object'||Array.isArray(input)||!['create','status','recover'].includes(input.action))return reply(400,{error:'invalid_request'});
  const keys=Object.keys(input).sort().join(',');
  if(keys!==(input.action==='create'?'action,capability,checkout,checkoutId,payer,slug':'action,capability,checkoutId,slug'))return reply(400,{error:'invalid_request'});
  if(input.action==='create'&&enabled!==true)return reply(503,{error:'commercial_pix_disabled'});
  const rpc=async(name,args)=>{
   const response=await fetcher(new URL('/rest/v1/rpc/'+name,supabaseUrl),{method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(args),redirect:'error',signal:AbortSignal.timeout(6000)});
   if(!response.ok)throw Error('rpc_rejected');
   return response.json();
  };
  try{
   const result=await checkout(input,{enabled,rpc,keyId,masterKey,fetcher,now});
   return reply(200,result);
  }catch(e){
   if(e?.message==='invalid_checkout')return reply(400,{error:'invalid_checkout'});
   if(e?.message==='commercial_pix_disabled')return reply(503,{error:'commercial_pix_disabled'});
   return reply(409,{error:'checkout_unconfirmed'});
  }
 };
}
