// Sandbox dispatch adapter. Only a trusted worker may call, after durable reservation.
const endpoint='https://entrega-api.99app.com/entrega/v1/order/create';
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(v);
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const clean=(v,max,required=true)=>{
 if(typeof v!=='string'||v.length>max||/[\u0000-\u001f\u007f]/.test(v)||required&&!v.trim())throw Error('invalid_fixture');
 return v.trim();
};
function place(p,postalKey){
 const a=p?.address,cep=clean(a?.cep,9),state=clean(a?.state,2);
 if(!/^\d{5}-?\d{3}$/.test(cep)||!/^([A-Z]{2})$/.test(state)||!/^\d{10,11}$/.test(p?.phone||''))throw Error('invalid_fixture');
 return {structured_address:{street:clean(a.street,180),number:clean(a.number||'',32,false),neighborhood:clean(a.neighborhood,120),city:clean(a.city,120),state,country:'BRASIL',[postalKey]:cep},name:clean(p.name,100),phone:p.phone,note:clean(p.note||'',250,false)};
}
export function build99EntregaTestDispatch(context){
 const {environment,environmentVerified,testFixture,externalOrderId,estimateId,vehicle,pickup,dropoff,postalKey,weight}=context||{};
 if(environment!=='sandbox'||environmentVerified!==true||testFixture!==true||!id(externalOrderId)||!id(estimateId)||!['moto','car'].includes(vehicle)||!['cep','CEP'].includes(postalKey)||!['1kg','5kg','10kg'].includes(weight))throw Error('unverified_context');
 return {vehicle_type:vehicle==='moto'?'entrega_moto':'entrega_car',external_order_id:externalOrderId,estimate_id:estimateId,pickup_info:place(pickup,postalKey),dropoff_info:place(dropoff,postalKey),package_info:{package_type:'food',package_weight:weight},need_pickup_code:true,need_dropoff_code:true,return_type:1};
}
export async function dispatchFingerprint(body){
 const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(body)));
 return Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,'0')).join('');
}
// begin() must atomically consume an approved reservation. No retries after begin.
// The trusted caller supplies server-owned synthetic fixture data, never browser input.
export async function dispatch99EntregaTest(context,{reservationId,begin,finish,fetcher=fetch}){
 if(!uuid.test(reservationId||'')||typeof begin!=='function'||typeof finish!=='function'||typeof context?.accessToken!=='string'||!context.accessToken.length||/\s/.test(context.accessToken))throw Error('unverified_context');
 const body=build99EntregaTestDispatch(context),fingerprint=await dispatchFingerprint(body);
 const claim=await begin(reservationId);
 if(claim?.state!=='sending'||claim.reservation!==reservationId||claim.accountId!==context.accountId||claim.externalOrderId!==body.external_order_id||claim.estimateId!==body.estimate_id||claim.fingerprint!==fingerprint||claim.feeCents!==context.confirmedFeeCents)throw Error('reservation_mismatch');
 let reference=null;
 try{
  const r=await fetcher(endpoint,{method:'POST',headers:{authorization:'Bearer '+context.accessToken,'content-type':'application/json',accept:'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(10000)});
  if(r.ok){const d=await r.json();if(d?.errno===0&&d.data?.external_order_id===body.external_order_id&&id(d.data?.order_id))reference=d.data.order_id}
 }catch{/* Ambiguous result remains locked. Never retry automatically. */}
 const saved=await finish(reservationId,reference);
 if(saved?.state!==(reference?'submitted':'uncertain'))throw Error('dispatch_persistence_unconfirmed');
 return {state:saved.state};
}
