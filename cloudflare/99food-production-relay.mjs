// Isolated public entry point. No secrets, no provider writes, no fabricated ACK.
const PATH="/api/integrations/webhooks/99food/production";
const TARGET="https://api.pitacco.com.br/99food/production";
const MAX=1048576;
function reply(status,errmsg){return Response.json({errno:1,errmsg},{status,headers:{"Cache-Control":"no-store"}})}
export async function relay(request,fetcher=fetch){
 const url=new URL(request.url);
 if(url.hostname!=="pitacco.com.br"||url.protocol!=="https:"||url.pathname!==PATH||url.search)return reply(404,"not found");
 if(request.method!=="POST")return reply(405,"method not allowed");
 const signature=request.headers.get("didi-header-sign");
 if(!signature||!/^[a-f0-9]{32}$/i.test(signature))return reply(403,"invalid signature");
 if(request.headers.has("content-encoding")||!request.body)return reply(400,"invalid body");
 const length=request.headers.get("content-length");
 if(length!==null&&(!/^[1-9][0-9]{0,6}$/.test(length)||Number(length)>MAX))return reply(413,"invalid length");
 let bytes=0;const chunks=[];const reader=request.body.getReader();
 try{
  while(true){const x=await reader.read();if(x.done)break;bytes+=x.value.byteLength;if(bytes>MAX){await reader.cancel();return reply(413,"invalid length")}chunks.push(x.value)}
 }catch{return reply(400,"invalid body")}
 if(bytes===0||length!==null&&bytes!==Number(length))return reply(400,"invalid body");
 const raw=new Uint8Array(bytes);let offset=0;for(const c of chunks){raw.set(c,offset);offset+=c.byteLength}
 try{
  const result=await fetcher(TARGET,{method:"POST",headers:{"didi-header-sign":signature,"content-type":"application/json","cache-control":"no-store"},body:raw,redirect:"manual",signal:AbortSignal.timeout(4500)});
  if(![200,400,403,413,503].includes(result.status))return reply(503,"receiver unavailable");
  const text=await result.text();if(text.length>512)return reply(503,"receiver unavailable");
  const data=JSON.parse(text);
  if(result.status===200&&data.errno===0&&data.errmsg==="ok")return Response.json({errno:0,errmsg:"ok"},{headers:{"Cache-Control":"no-store"}});
  if(result.status!==200&&data.errno===1)return reply(result.status,"receiver rejected");
  return reply(503,"receiver unavailable");
 }catch{return reply(503,"receiver unavailable")}
}
export default {fetch(request){return relay(request)}};
