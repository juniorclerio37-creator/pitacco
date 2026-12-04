// Read-only 99Entrega reconciliation. Source: https://entrega-api.99app.com/doc/api_reference.html (IV).
const endpoint='https://entrega-api.99app.com/entrega/v1/order/detail';
const statuses=new Set(['finding','waiting','delivering','completed','canceled','closed']);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
export async function query99EntregaDelivery({externalOrderId,accessToken,environment,environmentVerified},{fetcher=fetch}={}){
 if(environment!=='sandbox'||environmentVerified!==true||!id(externalOrderId)||typeof accessToken!=='string'||!accessToken.length||accessToken.length>8192||/\s/.test(accessToken))throw Error('unverified_context');
 const url=new URL(endpoint);url.searchParams.set('external_order_id',externalOrderId);
 let response;try{response=await fetcher(url.href,{method:'GET',headers:{authorization:'Bearer '+accessToken,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('provider_unavailable')}
 if(!response.ok)throw Error(response.status===401||response.status===403?'authentication_rejected':'provider_unavailable');
 let body;try{body=await response.json()}catch{throw Error('invalid_response')}
 const d=body?.data;
 if(body?.errno!==0||!d||d.external_order_id!==externalOrderId||!id(d.order_id)||!(d.new_order_id===''||id(d.new_order_id))||!statuses.has(d.status))throw Error('invalid_response');
 // A returned replacement may itself be pending; never treat the old status as its status.
 return {externalOrderId,orderId:d.order_id,replacementId:d.new_order_id||null,status:d.status};
}
// Resolve only a bound test delivery. Webhook payload is a trigger, never authority.
// No driver details, verification codes, addresses, or raw responses are persisted.
export async function reconcile99EntregaEvent(event,binding,{getToken,fetcher=fetch}={}){
 if(!event||!binding||binding.environment!=='sandbox'||binding.environmentVerified!==true||binding.accountId!==event.accountId||!id(binding.externalOrderId)||!id(binding.orderId)||!id(event.orderId)||typeof getToken!=='function')throw Error('unbound_event');
 if(event.externalOrderId!=null&&event.externalOrderId!==binding.externalOrderId)throw Error('binding_mismatch');
 if(event.orderId!==binding.orderId)throw Error('binding_mismatch');
 const token=await getToken(binding);
 const detail=await query99EntregaDelivery({externalOrderId:binding.externalOrderId,accessToken:token.accessToken,environment:binding.environment,environmentVerified:binding.environmentVerified},{fetcher});
 if(detail.replacementId!==null) return {state:'attention',reason:'replacement_requires_confirmation',externalOrderId:binding.externalOrderId};
 if(detail.orderId!==binding.orderId)return {state:'attention',reason:'replacement_requires_confirmation',externalOrderId:binding.externalOrderId};
 if(['completed','canceled','closed'].includes(binding.status)&&detail.status!==binding.status)return {state:'attention',reason:'terminal_conflict',externalOrderId:binding.externalOrderId};
 const rank={finding:0,waiting:1,delivering:2,completed:3};
 if(rank[binding.status]!==undefined&&rank[detail.status]!==undefined&&rank[detail.status]<rank[binding.status])return {state:'attention',reason:'status_regression',externalOrderId:binding.externalOrderId};
 return {state:'reconciled',externalOrderId:binding.externalOrderId,orderId:detail.orderId,status:detail.status};
}
