// Applies only to partner delivery quotations, never to own-courier delivery.
// Distances are trusted server route meters, not client values or straight-line radius.
export function eligiblePartnerVehicles(routeMeters){
 if(!Number.isSafeInteger(routeMeters)||routeMeters<=0||routeMeters>7000)return [];
 return routeMeters<=3000?['bike','moto']:['moto'];
}
// Unknown provider vehicle is not a motorcycle. Require explicit provider service
// support and a quote that guarantees the requested mode before offering it.
export function partnerQuoteVehicleAllowed(quote,routeMeters){
 return !!quote&&eligiblePartnerVehicles(routeMeters).includes(quote.vehicle)&&quote.vehicleVerified===true&&
 (quote.distanceMeters==null||Number.isSafeInteger(quote.distanceMeters)&&eligiblePartnerVehicles(quote.distanceMeters).includes(quote.vehicle));
}
export function planPartnerModalQuotes(routeMeters,services){
 if(!Array.isArray(services))return [];
 const eligible=eligiblePartnerVehicles(routeMeters);
 const providers=new Set(['99entrega','ifood-shipping','uber-direct','lalamove']);
 const seen=new Set();
 return services.filter(s=>s&&providers.has(s.provider)&&s.authorized===true&&s.serviceVerified===true&&eligible.includes(s.vehicle)&&typeof s.serviceType==='string'&&s.serviceType.length>0&&s.serviceType.length<=160).filter(s=>{const key=JSON.stringify([s.provider,s.vehicle,s.serviceType]);if(seen.has(key))return false;seen.add(key);return true}).map(({provider,vehicle,serviceType})=>({provider,vehicle,serviceType}));
}
