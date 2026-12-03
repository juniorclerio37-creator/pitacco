// Local-only diagnostics: never record headers, query strings, payloads or response bodies.
let rows=[];
const listeners=new Set();
export function mobileConnectionSnapshot(){return rows}
export function subscribeMobileConnection(fn){listeners.add(fn);return()=>listeners.delete(fn)}
function record(row){rows=[{...row,at:new Date().toISOString()},...rows].slice(0,8);for(const fn of listeners)fn()}
export function mobileDiagnosticFetch(fetcher=globalThis.fetch){
 return async (input,init)=>{
  let endpoint='API',method='GET';
  try{
   const u=new URL(typeof input==='string'||input instanceof URL?input:input.url);
   // Only API route names, not storage paths, IDs or other user-provided data.
   const match=u.pathname.match(/^\/(rest\/v1\/(?:rpc\/)?[a-z_][a-z0-9_]*|auth\/v1\/(?:token|user|logout|health)|functions\/v1\/[a-z0-9-]+)\/?$/);
   endpoint=match?u.hostname+'/'+match[1]:u.hostname+'/outro-recurso';
   method=String(init?.method||input?.method||'GET').toUpperCase();
   if(!['GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS'].includes(method))method='OUTRO';
  }catch{}
  const start=Date.now();
  try{
   const response=await fetcher(input,init);
   if(!response.ok)record({endpoint,method,result:'HTTP '+response.status,ms:Date.now()-start});
   return response;
  }catch(error){
   if(error?.name!=='AbortError')record({endpoint,method,result:'Falha de transporte (sem resposta HTTP)',ms:Date.now()-start});
   throw error;
  }
 };
}
