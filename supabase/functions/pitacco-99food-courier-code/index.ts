// Disabled-by-default, sandbox-only 99Food courier endpoint.
// Dedicated private DB connection; never use credentials in a client bundle.
// No raw request, code, token or provider response is logged.
import postgres from 'npm:postgres@3.4.7';
import {verifySandboxCourier,recoverSandboxCourier} from '../_shared/99food-sandbox-courier-service.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const projectUrl=env('SUPABASE_URL'),anon=env('SUPABASE_ANON_KEY')||env('SUPABASE_PUBLISHABLE_KEY');
const dbUrl=env('PITACCO_99FOOD_PRIVATE_DB_URL');
const enabled=env('PITACCO_99FOOD_COURIER_SANDBOX_ENABLED')==='true'&&!!dbUrl&&!!projectUrl&&!!anon;
const pilotScope=Object.freeze({environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3});
const origins=new Set(['https://entregador.pitacco.com.br','https://app.pitacco.com.br','https://pitacco.com.br','https://www.pitacco.com.br']);
const db=enabled?postgres(dbUrl,{max:2,idle_timeout:15,connect_timeout:5,prepare:false}):null;
const headers=(r:Request)=>{
 const h=new Headers({'content-type':'application/json; charset=utf-8','cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'});
 h.set('x-pitacco-99food-revision','pin-bound-v1');
 const origin=r.headers.get('origin');if(origin&&origins.has(origin)){h.set('access-control-allow-origin',origin);h.set('access-control-allow-methods','POST, OPTIONS');h.set('access-control-allow-headers','authorization,apikey,content-type,x-client-info,x-supabase-api-version');}
 return h;
};
const reply=(r:Request,status:number,body:object)=>new Response(JSON.stringify(body),{status,headers:headers(r)});
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
async function authJson(path:string,authorization:string,body?:object){
 const r=await fetch(new URL(path,projectUrl),{method:body?'POST':'GET',headers:{apikey:anon,authorization,'content-type':'application/json'},...(body?{body:JSON.stringify(body)}:{}),redirect:'error',signal:AbortSignal.timeout(6500)});
 if(!r.ok)return null;
 return await r.json();
}
Deno.serve(async request=>{
 const origin=request.headers.get('origin');
 if(origin&&!origins.has(origin))return reply(request,403,{status:'denied'});
 if(request.method==='OPTIONS')return new Response(null,{status:204,headers:headers(request)});
 if(request.method!=='POST')return reply(request,405,{status:'invalid_request'});
 if(!enabled||!db)return reply(request,503,{status:'disabled'});
 const authorization=request.headers.get('authorization')||'';
 if(!/^Bearer \S+$/.test(authorization))return reply(request,401,{status:'denied'});
 let input;
 try{const raw=await request.text();if(raw.length>512)throw Error();input=JSON.parse(raw);}catch{return reply(request,400,{status:'invalid_request'});}
 if(!input||typeof input.delivery_id!=='string'||!uuid.test(input.delivery_id))return reply(request,400,{status:'invalid_request'});
 // Authenticated exact-delivery check. Recover a durable positive acknowledgement
 // using a fresh official GET and the existing commit; never resend a PIN.
 if(input.operation==='status'&&Object.keys(input).every(k=>['delivery_id','operation'].includes(k))){
  try{
   const result=await recoverSandboxCourier({deliveryId:input.delivery_id,authorization},{
    enabled,pilotScope,
    validateActor:async(a:string)=>(await authJson('/auth/v1/user',a))?.id??null,
    lookupContext:(a:string,id:string)=>authJson('/rest/v1/rpc/pitacco_99food_driver_context',a,{p_delivery:id}),
    query:async(q:string,p:unknown[])=>({rows:await db.unsafe(q,p as never[])}),
    getMasterKey:async()=>env('PITACCO_INTEGRATION_MASTER_KEY')
   });
   return reply(request,result.status==='denied'?403:result.status==='disabled'?503:200,result);
  }catch{return reply(request,503,{status:'unavailable'});}
 }
 if(typeof input.code!=='string'||!/^\d{4}$/.test(input.code)||Object.keys(input).some(k=>!['delivery_id','code'].includes(k)))return reply(request,400,{status:'invalid_request'});
 try{
  const result=await verifySandboxCourier({deliveryId:input.delivery_id,code:input.code,authorization},{
   enabled,pilotScope,
   validateActor:async(a:string)=>(await authJson('/auth/v1/user',a))?.id??null,
   lookupContext:(a:string,id:string)=>authJson('/rest/v1/rpc/pitacco_99food_driver_context',a,{p_delivery:id}),
   query:async(q:string,p:unknown[])=>({rows:await db.unsafe(q,p as never[])}),
   getMasterKey:async()=>env('PITACCO_INTEGRATION_MASTER_KEY'),
   // The authorized cutover gate excludes older orders. Before enabling
   // it, stop all legacy action scripts and reconcile their reservations.
   // Check the live gate and new order on each reservation.
   legacyJournalExists:async({scope,localId}:{scope:typeof pilotScope,localId:string})=>{
    const r=await db.unsafe("SELECT EXISTS(SELECT 1 FROM public.orders o JOIN pitacco_private.food99_courier_pilots p ON p.store_id=o.store_id AND p.enabled AND o.created_at>=p.cutover_at WHERE o.id=$1::uuid AND o.store_id=$2::uuid AND o.source='99food' AND o.receipt->>'external_order_id'=$3) AS safe",[localId,scope.storeId,(scope as unknown as {orderId:string}).orderId]);
    return r[0]?.safe!==true;
   }
  });
  return reply(request,result.status==='denied'?403:result.status==='invalid_request'?400:result.status==='disabled'?503:200,result);
 }catch(e){
  // Exhaustion is a known local database error; no provider data is exposed.
  if(e instanceof Error&&e.message==='99FOOD_CODE_ATTEMPTS_EXHAUSTED')return reply(request,200,{status:'attempts_exhausted'});
  return reply(request,200,{status:'reconciliation_required'});
 }
});
