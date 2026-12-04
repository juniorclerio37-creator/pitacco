// 99Entrega estimate only, never order/create. Official API reference section I.
// The documented example and table differ on CEP casing and currency.
// Request casing is explicit per verified configuration; fees remain integer cents.
const endpoint='https://entrega-api.99app.com/entrega/v1/order/estimate';
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(v);
const states=new Set('AC AL AP AM BA CE DF ES GO MA MT MS MG PA PB PR PE PI RJ RN RS RO RR SC SP SE TO'.split(' '));
function text(value,max,required=true){
 if(value==null&&!required)return undefined;
 if(typeof value!=='string'||value.length>max||/[\u0000-\u001f\u007f]/.test(value)||required&&!value.trim())throw Error('invalid_address');
 return value.trim();
}
function address(a,postalKey){
 const cep=text(a?.cep,9);
 if(!/^\d{5}-?\d{3}$/.test(cep)||!states.has(a.state))throw Error('invalid_address');
 return {structured_address:{street:text(a.street,180),...(a.number!=null?{number:text(a.number,32,false)}:{}),neighborhood:text(a.neighborhood,120),city:text(a.city,120),state:a.state,country:'BRASIL',[postalKey]:cep}};
}
function seconds(value){
 const n=typeof value==='string'&&/^\d{10}$/.test(value)?Number(value):value;
 return Number.isSafeInteger(n)&&n>=1000000000&&n<=9999999999?n*1000:NaN;
}
export async function quote99Entrega(context,{fetcher=fetch,now=Date.now}={}){
 const {environment,environmentVerified,testFixture,externalOrderId,vehicle,pickup,dropoff,accessToken,postalKey}=context||{};
 if(environment!=='sandbox'||environmentVerified!==true||testFixture!==true||!id(externalOrderId)||!['moto','car'].includes(vehicle)||!['cep','CEP'].includes(postalKey)||typeof accessToken!=='string'||!accessToken.length||accessToken.length>8192||/\s/.test(accessToken))throw Error('unverified_context');
 // Coordinates intentionally omitted until the provider confirms conflicting lat/lng labels.
 // No personal names, phone numbers, apartment/complement or payment details transmitted.
 const body={vehicle_type:vehicle==='moto'?'entrega_moto':'entrega_car',external_order_id:externalOrderId,pickup_info:address(pickup,postalKey),dropoff_info:address(dropoff,postalKey),return_type:1};
 let response;
 try{response=await fetcher(endpoint,{method:'POST',headers:{authorization:'Bearer '+accessToken,'content-type':'application/json',accept:'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('provider_unavailable')}
 if(!response.ok)throw Error(response.status===401||response.status===403?'authentication_rejected':'provider_unavailable');
 let data;try{data=await response.json()}catch{throw Error('invalid_response')}
 const d=data?.data,created=seconds(d?.created_time),expires=seconds(d?.expires_time),time=now();
 if(data?.errno!==0||!id(d?.id)||!['BRL','R$'].includes(d.currency)||!Number.isSafeInteger(d.fee)||d.fee<0||!Number.isFinite(time)||!Number.isFinite(created)||!Number.isFinite(expires)||created>time+60000||expires<=time||expires<=created||expires-created>86400000||!Number.isSafeInteger(d.delivery_distance)||d.delivery_distance<0)throw Error('invalid_response');
 const duration=typeof d.delivery_duration==='string'&&/^\d{1,4}$/.test(d.delivery_duration)?Number(d.delivery_duration):d.delivery_duration;
 if(!Number.isSafeInteger(duration)||duration<0||duration>1440)throw Error('invalid_response');
 return {provider:'99entrega',environment:'sandbox',estimateId:d.id,externalOrderId,currency:'BRL',feeCents:d.fee,createdAt:created,expiresAt:expires,distanceMeters:d.delivery_distance,durationMinutes:duration,vehicle};
}
