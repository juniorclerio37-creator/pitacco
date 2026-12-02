// Read-only check of a candidate against currently linked central merchants.
const root='https://merchant-api.ifood.com.br';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
export async function checkIfoodCoverage({candidate,legacy,merchants,fetcher=fetch}){
 const c=candidate?.credentials;
 if(!c?.client_id||!c?.client_secret||!legacy?.client_id||!legacy?.client_secret)throw Error('configuration');
 if(!Array.isArray(merchants)||merchants.length>20||!merchants.every(x=>typeof x==='string'&&uuid.test(x)))throw Error('scope');
 const sameApplication=c.client_id===legacy.client_id;
 const signingSecretUnchanged=c.client_secret===legacy.client_secret;
 const response=await fetcher(root+'/authentication/v1.0/oauth/token',{method:'POST',body:new URLSearchParams({grantType:'client_credentials',clientId:c.client_id,clientSecret:c.client_secret}),redirect:'error',signal:AbortSignal.timeout(8000)});
 const token=response.ok?(await response.json())?.accessToken:null;
 if(typeof token!=='string'||!token)return {authenticated:false,same_application:sameApplication,signing_secret_unchanged:signingSecretUnchanged,total:merchants.length,confirmed:0,unconfirmed:merchants.length,activation_allowed:false};
 let confirmed=0;
 for(let i=0;i<merchants.length;i+=5){
  const batch=await Promise.allSettled(merchants.slice(i,i+5).map(async id=>{
   const r=await fetcher(root+'/merchant/v1.0/merchants/'+id,{headers:{authorization:'Bearer '+token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(6000)});
   return r.ok&&(await r.json())?.id===id;
  }));
  confirmed+=batch.filter(x=>x.status==='fulfilled'&&x.value===true).length;
 }
 return {authenticated:true,same_application:sameApplication,signing_secret_unchanged:signingSecretUnchanged,total:merchants.length,confirmed,unconfirmed:merchants.length-confirmed,activation_allowed:false};
}
