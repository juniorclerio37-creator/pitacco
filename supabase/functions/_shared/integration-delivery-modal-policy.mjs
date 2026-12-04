// Applies only to partner delivery quotations, never to own-courier delivery.
// Distances are trusted server route meters, not client values or straight-line radius.
export function eligiblePartnerVehicles(routeMeters){
 if(!Number.isSafeInteger(routeMeters)||routeMeters<=0||routeMeters>7000)return [];
 return routeMeters<=3000?['bike','moto']:['moto'];
}
// Only Lalamove has merchant-selectable bicycle and motorcycle services.
export function partnerVehicleWithinPolicy(provider,vehicle,meters){
 if(!Number.isSafeInteger(meters)||meters<1||meters>7000)return false;
 if(provider==='lalamove')return eligiblePartnerVehicles(meters).includes(vehicle);
 if(provider==='ifood-shipping')return ['bike','moto'].includes(vehicle);
 return ['99entrega','uber-direct'].includes(provider)&&vehicle==='moto';
}
// Verification still required for dispatchable offers; an unknown vehicle
// may be shown as informational, not falsely attested as a motorcycle.
export function partnerQuoteVehicleAllowed(quote,routeMeters,distanceSource){
 if(!quote)return false;
 // iFood chooses its own vehicle. Only the verified test service may use
 // this explicit non-vehicle marker; it never implies a confirmed bike/moto.
 if(quote.provider==='ifood-shipping'&&quote.vehicle==='provider_assigned')return quote.environment==='sandbox'&&quote.serviceVerified===true&&quote.vehicleVerified===false&&distanceSource==='partner'&&routeMeters===null&&Number.isSafeInteger(quote.distanceMeters)&&quote.distanceMeters>=1&&quote.distanceMeters<=7000;
 if(quote.vehicleVerified!==true)return false;
 const allowed=m=>partnerVehicleWithinPolicy(quote.provider,quote.vehicle,m);
 if(distanceSource==='partner')return routeMeters===null&&allowed(quote.distanceMeters);
 return allowed(routeMeters)&&(quote.distanceMeters==null||allowed(quote.distanceMeters));
}
export function planPartnerModalQuotes(routeMeters,services,distanceSource){
 if(!Array.isArray(services))return [];
 // Before requesting quotes we only know supported service types, not distance.
 const providers=new Set(['99entrega','ifood-shipping','uber-direct','lalamove']);
 const seen=new Set();
 return services.filter(s=>s&&providers.has(s.provider)&&s.authorized===true&&s.serviceVerified===true&&(distanceSource==='partner'&&routeMeters===null?partnerVehicleWithinPolicy(s.provider,s.vehicle,1):partnerVehicleWithinPolicy(s.provider,s.vehicle,routeMeters))&&typeof s.serviceType==='string'&&s.serviceType.length>0&&s.serviceType.length<=160).filter(s=>{const key=JSON.stringify([s.provider,s.vehicle,s.serviceType]);if(seen.has(key))return false;seen.add(key);return true}).map(({provider,vehicle,serviceType})=>({provider,vehicle,serviceType}));
}
