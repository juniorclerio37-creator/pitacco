// Bounded read-only startup retries; never retry mutations or permission failures.
export function retryableStartupRead(result){
 const code=String(result?.error?.code||'');
 const status=Number(result?.status||0);
 if(['42501','PGRST116','PGRST301','PGRST302','28P01'].includes(code)||[400,401,403,404].includes(status))return false;
 return [0,408,429,500,502,503,504].includes(status)||['57014','PGRST000','PGRST001','PGRST002','PGRST003'].includes(code);
}
export async function startupRead(build,{timeout=8000,delay=350,attempts=2}={}){
 for(let i=0;i<attempts;i++){
  const controller=new AbortController();
  const timer=setTimeout(()=>controller.abort(),timeout);
  let result;
  try{result=await build(controller.signal)}
  catch(error){result={error,status:0}}
  finally{clearTimeout(timer)}
  if(!result?.error)return result;
  if(i===attempts-1||!retryableStartupRead(result))throw result.error;
  await new Promise(resolve=>setTimeout(resolve,delay));
 }
}
