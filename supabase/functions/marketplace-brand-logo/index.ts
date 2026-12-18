import {canonicalMarketplaceLogo,MAX_LOGO} from './canonical-logo.ts';
const uuid=/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const hex=/^[a-f0-9]{64}$/;
const origins=new Set(['https://app.pitacco.com.br','https://admin.pitacco.com.br','http://tauri.localhost','https://tauri.localhost','tauri://localhost']);
const BUCKET='pitacco-marketplace-logos';
const MAX_WIRE=1500000,MAX_READ=5242880;
const isId=(x:unknown)=>typeof x==='string'&&uuid.test(x);
const b64=(bytes:Uint8Array)=>{let s='';for(let i=0;i<bytes.length;i+=8192)s+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(s)};
async function bounded(stream:ReadableStream<Uint8Array>|null,limit:number){
 if(!stream)throw Error('empty');
 const reader=stream.getReader();const chunks:Uint8Array[]=[];let n=0;
 try{while(true){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>limit){await reader.cancel();throw Error('too large')}chunks.push(value)}}finally{reader.releaseLock()}
 const result=new Uint8Array(n);let offset=0;for(const c of chunks){result.set(c,offset);offset+=c.length}return result;
}
async function sha(bytes:Uint8Array){return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new Uint8Array(bytes))),x=>x.toString(16).padStart(2,'0')).join('')}
Deno.serve(async(req:Request)=>{
 const origin=req.headers.get('origin');
 const headers:Record<string,string>={'Cache-Control':'private, no-store','Vary':'Origin','X-Content-Type-Options':'nosniff','Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info, x-supabase-api-version'};
 if(origin&&origins.has(origin))headers['Access-Control-Allow-Origin']=origin;
 const reply=(status:number,body:unknown=null)=>body===null?new Response(null,{status,headers}):Response.json(body,{status,headers});
 if(origin&&!origins.has(origin))return reply(403);
 if(req.method==='OPTIONS')return reply(204);
 if(req.method!=='POST')return reply(405);
 const authorization=req.headers.get('authorization')||'';
 if(!/^Bearer [^ ]+$/.test(authorization))return reply(401);
 const base=Deno.env.get('SUPABASE_URL'),anon=Deno.env.get('SUPABASE_ANON_KEY'),service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
 if(!base||!anon||!service)return reply(503);
 const userHeaders={apikey:anon,Authorization:authorization},adminHeaders={apikey:service,Authorization:'Bearer '+service};
 const api=(path:string,init:RequestInit)=>fetch(base+path,{...init,signal:AbortSignal.timeout(8000),redirect:'error'});
 const rpc=async(name:string,body:unknown,admin=false)=>{
  const r=await api('/rest/v1/rpc/'+name,{method:'POST',headers:{...(admin?adminHeaders:userHeaders),'Content-Type':'application/json'},body:JSON.stringify(body)});
  if(!r.ok)throw Error('rpc unavailable');return await r.json();
 };
 const path=(store:string,connection:string,digest:string)=>'marketplace-logos/'+store+'/'+connection+'/'+digest;
 const download=async(object:string,expected:string,size?:number)=>{
  const res=await api('/storage/v1/object/authenticated/'+BUCKET+'/'+object,{headers:adminHeaders});
  if(!res.ok)throw Error('image unavailable');const bytes=await bounded(res.body,MAX_READ);
  if((size!==undefined&&bytes.length!==size)||await sha(bytes)!==expected)throw Error('integrity');return bytes;
 };
 try{
  if(Number(req.headers.get('content-length')||0)>MAX_WIRE)return reply(413);
  const user=await api('/auth/v1/user',{headers:userHeaders});if(!user.ok)return reply(401);
  const actor=(await user.json()).id;if(!isId(actor))return reply(401);
  const body=JSON.parse(new TextDecoder().decode(await bounded(req.body,MAX_WIRE)));
  if(!body||!isId(body.store_id)||!isId(body.connection_id)||!isId(body.revision))return reply(400);
  if(body.action==='read'||body.action==='read-order'){
   const manual=body.action==='read-order';
   if(!isId(manual?body.order_id:body.job_id))return reply(400);
   const common={p_store:body.store_id,p_connection:body.connection_id,p_revision:body.revision};
   const args=manual?{...common,p_order:body.order_id}:{...common,p_job:body.job_id};
   const name=manual?'pitacco_marketplace_order_logo_v2':'pitacco_marketplace_print_logo_v2';
   const meta=await rpc(name,args);
   if(!meta||!hex.test(meta.sha256)||!['image/png','image/jpeg'].includes(meta.mime)||!Number.isSafeInteger(meta.size_bytes)||meta.size_bytes<4||meta.size_bytes>MAX_READ)return reply(404);
   const bytes=await download(path(body.store_id,body.connection_id,meta.sha256),meta.sha256,meta.size_bytes);
   const again=await rpc(name,args);if(!again||again.sha256!==meta.sha256||again.mime!==meta.mime)return reply(404);
   return reply(200,{connectionId:body.connection_id,revision:body.revision,mime:meta.mime,image:b64(bytes)});
  }
  if(body.action!=='replace'||!['ifood','99food'].includes(body.provider)||typeof body.name!=='string'||typeof body.image!=='string'||body.image.length>Math.ceil(MAX_LOGO/3)*4)return reply(400);
  const name=body.name.normalize('NFC').trim().replace(/ +/g,' ');
  if(!name||[...name].length>200||/[\x00-\x1f\x7f-\x9f]/.test(name))return reply(400);
  const rows=await rpc('pitacco_marketplace_accounts_v2',{p_store:body.store_id,p_provider:body.provider});
  if(!Array.isArray(rows)||!rows.some(r=>r.id===body.connection_id&&r.store_id===body.store_id&&r.revision===body.revision&&['authorized','paused'].includes(r.state)))return reply(403);
  let output:Uint8Array;
  try{const raw=Uint8Array.from(atob(body.image),c=>c.charCodeAt(0));output=canonicalMarketplaceLogo(raw)}catch{return reply(422)}
  const digest=await sha(output),object=path(body.store_id,body.connection_id,digest);
  // Never overwrite an immutable object. A retry may reuse an identical object.
  await api('/storage/v1/object/'+BUCKET+'/'+object,{method:'POST',headers:{...adminHeaders,'Content-Type':'image/jpeg','x-upsert':'false'},body:new Blob([new Uint8Array(output)],{type:'image/jpeg'})});
  await download(object,digest,output.length);
  const revision=await rpc('pitacco_marketplace_logo_commit_v2',{p_actor:actor,p_store:body.store_id,p_connection:body.connection_id,p_expected:body.revision,p_name:name,p_sha:digest,p_size:output.length},true);
  if(!isId(revision)||revision===body.revision)return reply(409);
  return reply(200,{connectionId:body.connection_id,revision});
 }catch{return reply(503)}
});
