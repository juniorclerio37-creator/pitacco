// The return ledger is separate from the legacy delivery status.
export function ownReturnRequestAllowed(d,c){
 return c?.fleet_type==='propria'&&d?.store_id===c.store_id&&d.courier_id===c.id&&d.logistics_provider==='loja'&&Boolean(d.collected_at)&&!d.delivery_code_verified_at&&['aceita','retirada'].includes(d.status);
}
export function ownReturnReasons(d,c){
 if(!ownReturnRequestAllowed(d,c))return [];
 return [...(d.status==='retirada'&&d.arrived_at?['customer_missing']:[]),'damaged'];
}
export function returnNavigation(r,provider){
 if(r?.state!=='returning'||typeof r.latitude!=='number'||typeof r.longitude!=='number'||!Number.isFinite(r.latitude)||!Number.isFinite(r.longitude)||Math.abs(r.latitude)>90||Math.abs(r.longitude)>180)return null;
 const point=r.latitude+','+r.longitude;
 return provider==='waze'?'https://waze.com/ul?ll='+encodeURIComponent(point)+'&navigate=yes':'https://www.google.com/maps/dir/?api=1&destination='+encodeURIComponent(point);
}
export function splitCourierReturns(deliveries,rows){
 const returns=new Map((Array.isArray(rows)?rows:[]).filter(r=>r?.delivery_id&&['requested','returning','at_store','received'].includes(r.state)).map(r=>[r.delivery_id,r]));
 return {ordinary:deliveries.filter(d=>!returns.has(d.id)),active:[...returns.values()].filter(r=>r.state!=='received'),received:[...returns.values()].filter(r=>r.state==='received')};
}

 // New uncollected assignments never delay the return. Other packages already
 // in custody take precedence; exclude authorized returns, not pending requests.
export function outstandingCollectedStops(deliveries,rows){
 const returning=new Set((Array.isArray(rows)?rows:[]).filter(r=>['returning','at_store','received'].includes(r.state)).map(r=>r.delivery_id));
 return (Array.isArray(deliveries)?deliveries:[]).filter(d=>d?.id&&d.collected_at&&!['entregue','cancelada'].includes(d.status)&&!returning.has(d.id));
}
export function returnRouteReady(deliveries,rows){return outstandingCollectedStops(deliveries,rows).length===0;}
