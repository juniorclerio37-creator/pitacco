import {createLalamoveMerchantReceiver} from './handler.mjs';
const env=(name:string)=>Deno.env.get(name)||'';
const url=env('SUPABASE_URL'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let master:Uint8Array|null=null;
try{const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){const b=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));if(b.length===32&&btoa(String.fromCharCode(...b))===encoded)master=b}}catch{/* disabled */}
const rpc=async(name:string,payload:unknown)=>{
 if(!url||!serviceKey)throw Error('unavailable');
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('unavailable');return r.json();
};
const receive=createLalamoveMerchantReceiver({
 load:({receiverId,environment}:{receiverId:string;environment:string})=>rpc('pitacco_lalamove_merchant_receiver_context',{p_receiver:receiverId,p_environment:environment}),
 record:(payload:unknown)=>rpc('pitacco_lalamove_merchant_inbox_record',payload),
 resolveKey:async(id:string)=>{if(!master||id!==keyId)throw Error('unknown_key');return master}
});
Deno.serve(async req=>{
 const reply=(status:number)=>new Response(null,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
 if(env('PITACCO_LALAMOVE_MERCHANT_WEBHOOK_ENABLED')!=='true'||!master||!keyId||!serviceKey||!url)return reply(503);
 const configured=env('PITACCO_PARTNER_WEBHOOK_RELAY_KEY'),provided=req.headers.get('x-pitacco-relay-key')||'';
 if(!/^[A-Za-z0-9_-]{43,128}$/.test(configured)||provided.length!==configured.length)return reply(403);
 const a=new TextEncoder().encode(configured),b=new TextEncoder().encode(provided);let diff=0;
 for(let i=0;i<a.length;i++)diff|=a[i]^b[i];if(diff!==0)return reply(403);
 const u=new URL(req.url),match=/^(?:\/functions\/v1)?\/integration-lalamove-merchant-webhook\/(sandbox)\/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$/.exec(u.pathname);
 if(!match||u.search)return reply(404);
 return receive(req,{environment:match[1],receiverId:match[2]});
});
