import {create99EntregaWebhookReceiver,select99StoreReceiver} from './handler.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY');
type Receiver={id:string,storeId?:string,revision?:number,environment:string,enabled:boolean,secret:string,encoding:string};
let receivers:Receiver[]=[];
try{const raw=env('PITACCO_99ENTREGA_STORE_WEBHOOK_RECEIVERS');if(raw&&raw.length<=65536){const parsed=JSON.parse(raw);if(Array.isArray(parsed)&&parsed.length<=64)receivers=parsed}}catch{/* unavailable */}
async function rpc(name:string,payload:unknown){
 if(!url||!serviceKey)throw Error('unavailable');
 const response=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!response.ok)throw Error('persistence_failed');return response.json();
}
Deno.serve(create99EntregaWebhookReceiver({
 loadAccount:async(id:string|null)=>{
  let a:Receiver|null=null;
  if(id===null&&env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ENABLED')==='true')a={id:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ACCOUNT_ID'),environment:'sandbox',enabled:true,secret:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_SECRET'),encoding:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ENCODING')};
  if(id!==null&&env('PITACCO_99ENTREGA_STORE_WEBHOOK_ENABLED')==='true')a=select99StoreReceiver(id,receivers,env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_SECRET'));
  if(!a)return null;
  const d=await rpc('pitacco_99entrega_webhook_context',{p_account:a.id,p_store:a.storeId??null,p_revision:a.revision??null});
  return d?.account_id===a.id&&d.store_id===(a.storeId??null)&&d.credential_revision===(a.revision??null)&&d.environment==='sandbox'&&d.encoding===a.encoding?a:null;
 },
 record:(payload:Record<string,unknown>,a:Receiver)=>rpc('pitacco_99entrega_scoped_inbox_record',{...payload,p_store:a.storeId??null,p_revision:a.revision??null,p_encoding:a.encoding})
}));
