// Dedicated merchant payload; only scoped opaque identifiers and arrival time.
export function merchantFirebaseMessage(event){
 const uuid=s=>typeof s==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(s);
 if(!event||!uuid(event.event_id)||!uuid(event.store_id)||!uuid(event.order_id)||!uuid(event.registration_id)||!Number.isSafeInteger(Number(event.created_ms))||typeof event.token!=='string'||event.token.length<32)throw Error('Invalid merchant push event');
 return {message:{token:event.token,data:{kind:'merchant_order_arrival_v1',store_id:event.store_id,order_id:event.order_id,registration_id:event.registration_id,created_ms:String(event.created_ms)},android:{priority:'HIGH',ttl:'180s'}}};
}
