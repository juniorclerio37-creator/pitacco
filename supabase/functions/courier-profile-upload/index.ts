// Server validates the actual JPEG and strips metadata before writing private storage.
import jpeg from "npm:jpeg-js@0.4.4";
const MAX=262144;
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const origin="https://entregador.pitacco.com.br";
const headers={"Access-Control-Allow-Origin":origin,"Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info","Vary":"Origin","Cache-Control":"no-store"};
Deno.serve(async (req:Request)=>{
 const reply=(status:number)=>new Response(null,{status,headers});
 if(req.headers.get("origin")!==origin)return reply(403);
 if(req.method==="OPTIONS")return reply(204);
 if(req.method!=="POST")return reply(405);
 if(req.headers.get("content-type")?.split(";")[0]!=="image/jpeg")return reply(415);
 const base=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),anon=Deno.env.get("SUPABASE_ANON_KEY");
 const bearer=req.headers.get("authorization");
 if(!base||!key||!anon)return reply(503);
 if(!bearer||!/^Bearer [^ ]+$/.test(bearer))return reply(401);
 try{
  const clientHeaders={apikey:anon,Authorization:bearer};
  const adminHeaders={apikey:key,Authorization:"Bearer "+key};
  const request=(path:string,init:RequestInit)=>fetch(base+path,{...init,signal:AbortSignal.timeout(5000)});
  const user=await request("/auth/v1/user",{headers:clientHeaders});
  if(!user.ok)return reply(user.status===401?401:503);
  const actor=(await user.json()).id;
  if(typeof actor!=="string"||!uuid.test(actor))return reply(401);
  const checkSession=async()=>{
   const result=await request("/rest/v1/rpc/pitacco_courier_session_ready",{method:"POST",headers:{...clientHeaders,"Content-Type":"application/json"},body:"{}"});
   return result.ok&&await result.json()===true;
  };
  if(!await checkSession())return reply(403);
  if(Number(req.headers.get("content-length")||0)>MAX)return reply(413);
  const gate=await request("/rest/v1/rpc/pitacco_reserve_courier_photo_upload",{method:"POST",headers:{...adminHeaders,"Content-Type":"application/json"},body:JSON.stringify({p_user:actor})});
  if(!gate.ok)return reply(503);
  if(await gate.json()!==true)return reply(429);
  if(!req.body)return reply(400);
  const reader=req.body.getReader();
  const bytes=new Uint8Array(MAX);let length=0;
  try{
   while(true){const {done,value}=await reader.read();if(done)break;
    if(length+value.length>MAX){await reader.cancel();return reply(413);}
    bytes.set(value,length);length+=value.length;
   }
  }finally{reader.releaseLock();}
  let output:Uint8Array;
  try{
   if(length<4||bytes[0]!==255||bytes[1]!==216||bytes[length-2]!==255||bytes[length-1]!==217)return reply(422);
   const decoded=jpeg.decode(bytes.subarray(0,length),{useTArray:true,formatAsRGBA:true,tolerantDecoding:false,maxResolutionInMP:1,maxMemoryUsageInMB:24});
   if(decoded.width!==512||decoded.height!==512||decoded.data.length!==512*512*4)return reply(422);
   output=new Uint8Array(jpeg.encode({width:512,height:512,data:decoded.data},80).data);
   if(output.length>MAX)return reply(422);
  }catch{return reply(422);}
  if(!await checkSession())return reply(403);
  const result=await request("/storage/v1/object/courier-profile-photos/"+actor.toLowerCase()+"/profile.jpg",{method:"POST",headers:{...adminHeaders,"Content-Type":"image/jpeg","x-upsert":"true","cache-control":"max-age=0"},body:output});
  return reply(result.ok?204:503);
 }catch{return reply(503);}
});
