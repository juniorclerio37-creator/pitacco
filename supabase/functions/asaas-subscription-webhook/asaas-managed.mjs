// Never fall back to an old key on a failed Vault lookup.
export async function readAsaasManaged(url,serviceKey,fetcher=fetch){
 if(!url||!serviceKey)throw Error('configuration');
 const r=await fetcher(new URL('/rest/v1/rpc/pitacco_asaas_managed_runtime',url),{method:'POST',redirect:'error',signal:AbortSignal.timeout(6000),headers:{apikey:serviceKey,...(serviceKey.startsWith('sb_secret_')?{}:{authorization:'Bearer '+serviceKey}),'content-type':'application/json'},body:'{}'});
 if(!r.ok)throw Error('vault');
 return r.json();
}
export async function resolveAsaasProduction(url,serviceKey,legacy,fetcher=fetch){
 const managed=await readAsaasManaged(url,serviceKey,fetcher);
 const c=managed===null?legacy:managed?.current;
 if(!c?.api_key||!c?.webhook_token)throw Error('configuration');
 return c;
}
export async function asaasWallet(apiKey,fetcher=fetch){
 const r=await fetcher('https://api.asaas.com/v3/wallets/',{headers:{access_token:apiKey,accept:'application/json','user-agent':'Pitacco/1.0'},redirect:'error',signal:AbortSignal.timeout(10000)});
 if(!r.ok)throw Error('provider');
 const d=await r.json();
 const ids=Array.isArray(d?.data)?d.data.map(x=>x?.id):[];
 if(d.hasMore!==false||ids.length!==1||typeof ids[0]!=='string'||! /^[a-f0-9-]{36}$/i.test(ids[0]))throw Error('wallet');
 return ids[0];
}
