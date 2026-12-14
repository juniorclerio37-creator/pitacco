// #401: private image proxy; order token is the only customer credential.
// Do not log tokens, storage paths, image bytes or upstream error bodies.
const corsHeaders = (origin: string | null) => ({
  "Access-Control-Allow-Origin": origin && ["https://pitacco.com.br","https://www.pitacco.com.br"].includes(origin) ? origin : "https://pitacco.com.br",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Vary": "Origin",
  "Cache-Control": "private, no-store, max-age=0",
  "X-Content-Type-Options": "nosniff",
});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const objectPath=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/profile\.jpg$/;
Deno.serve(async (request: Request) => {
  const headers=corsHeaders(request.headers.get("origin"));
  const empty=(status=404)=>new Response(null,{status,headers});
  if(request.method==="OPTIONS")return empty(204);
  if(request.method!=="POST")return empty(405);
  try{
    const origin=request.headers.get("origin");
    if(origin&&!["https://pitacco.com.br","https://www.pitacco.com.br"].includes(origin))return empty();
    const raw=await request.text();
    if(raw.length>160)return empty();
    const body=JSON.parse(raw);
    if(!body||Object.keys(body).length!==1||typeof body.token!=="string"||!uuid.test(body.token))return empty();
    const base=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!base||!key)return empty(503);
    const auth={apikey:key,Authorization:"Bearer "+key};
    const resolvePath=async()=>{
      const result=await fetch(base+"/rest/v1/rpc/pitacco_tracking_courier_photo_path",{
        method:"POST",headers:{...auth,"Content-Type":"application/json"},body:JSON.stringify({p_token:body.token}),signal:AbortSignal.timeout(5000)
      });
      if(!result.ok)return null;
      const value=await result.json();
      return typeof value==="string"&&objectPath.test(value)?value:null;
    };
    const path=await resolvePath();
    if(!path)return empty();
    const image=await fetch(base+"/storage/v1/object/authenticated/courier-profile-photos/"+path,{headers:auth,signal:AbortSignal.timeout(5000)});
    if(!image.ok)return empty();
    const bytes=new Uint8Array(await image.arrayBuffer());
    if(bytes.length<4||bytes.length>262144||bytes[0]!==255||bytes[1]!==216||bytes[2]!==255||bytes[bytes.length-2]!==255||bytes[bytes.length-1]!==217)return empty();
    if(await resolvePath()!==path)return empty();
    return new Response(bytes,{headers:{...headers,"Content-Type":"image/jpeg","Content-Disposition":"inline; filename=entregador.jpg"}});
  }catch{return empty();}
});
