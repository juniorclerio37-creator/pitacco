// The order's immutable snapshot, not the store's current brand or a provider payload alias.
export function orderMarketplaceIdentity(order){
 const r=order?.receipt||{},s=r.marketplace_identity;
 const provider=order?.source;
 if(!['ifood','99food'].includes(provider)||typeof r.marketplace_connection_id!=='string'||
 !s||s.connection_id!==r.marketplace_connection_id||s.provider!==provider||typeof s.name!=='string'||!s.name.trim())return null;
 return {connectionId:s.connection_id,provider,name:s.name.trim()};
}
export function marketplaceOrderName(order){return orderMarketplaceIdentity(order)?.name||'';}
export function marketplaceOrderOptions(orders){
 const result=new Map();
 for(const order of orders||[]){const i=orderMarketplaceIdentity(order);if(i&&!result.has(i.connectionId))result.set(i.connectionId,i);}
 return [...result.values()].sort((a,b)=>a.provider.localeCompare(b.provider)||a.name.localeCompare(b.name));
}
export function filterMarketplaceOrders(orders,connectionId){
 return connectionId&&connectionId!=='all'?(orders||[]).filter(o=>orderMarketplaceIdentity(o)?.connectionId===connectionId):orders||[];
}
