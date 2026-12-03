// 99Entrega official OAuth client_credentials. No delivery or payment mutations.
const endpoint='https://entrega-api.99app.com/oauth/v1/token';
const scope='entrega.order';
export async function get99EntregaToken(fields,{fetcher=fetch,now=Date.now}={}){
 const id=fields?.client_id,secret=fields?.client_secret;
 if(typeof id!=='string'||id.length<1||id.length>512||typeof secret!=='string'||secret.length<1||secret.length>2048)throw Error('invalid_credentials');
 let response;
 try{
  response=await fetcher(endpoint,{method:'POST',headers:{'content-type':'application/json',accept:'application/json'},body:JSON.stringify({client_id:id,client_secret:secret,grant_type:'client_credentials',scope}),redirect:'error',signal:AbortSignal.timeout(8000)});
 }catch{throw Error('provider_unavailable')}
 if(!response.ok)throw Error(response.status===401||response.status===403?'credentials_rejected':'provider_unavailable');
 let data;
 try{data=await response.json()}catch{throw Error('invalid_provider_response')}
 if(data?.errno!==0)throw Error('credentials_or_scope_rejected');
 const d=data.data;
 if(typeof d?.access_token!=='string'||d.access_token.length<1||d.access_token.length>8192||/[\r\n]/.test(d.access_token)||d.token_type?.toLowerCase()!=='bearer'||typeof d.scope!=='string'||!d.scope.split(/\s+/).includes(scope)||!Number.isSafeInteger(d.expires_in)||d.expires_in<1||d.expires_in>604800)throw Error('invalid_provider_response');
 return {accessToken:d.access_token,expiresAt:now()+d.expires_in*1000,scope};
}
// Redacted result suitable for an authorized administrative UI.
// OAuth success proves authentication/scope only, not account environment or homologation.
export async function probe99Entrega(fields,options){
 const token=await get99EntregaToken(fields,options);
 return {authenticated:true,scope:token.scope,expires_at:new Date(token.expiresAt).toISOString(),environment_verified:false,homologated:false};
}
