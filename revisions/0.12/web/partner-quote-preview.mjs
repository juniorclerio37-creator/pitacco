// Validate only the redacted, persisted quotation projection.
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
export const partnerNames={'lalamove':'Lalamove','uber-direct':'Uber Direct'};
export function previewQuotes(result,now=Date.now(),vehicle='all',sort='price'){
 if(result?.available!==true||result.operational!==false||!Array.isArray(result.quotes)||result.quotes.length>4)return [];
 const rows=result.quotes.filter(q=>uuid.test(q?.quoteId||'')&&Object.hasOwn(partnerNames,q.provider)&&(q.provider==='lalamove'?['bike','moto'].includes(q.vehicle):q.vehicle==='moto')&&q.currency==='BRL'&&Number.isSafeInteger(q.feeCents)&&q.feeCents>=0&&Number.isSafeInteger(q.expiresAt)&&q.expiresAt>now&&(q.durationMinutes===null||Number.isSafeInteger(q.durationMinutes)&&q.durationMinutes>=0)&&(q.distanceMeters===null||Number.isSafeInteger(q.distanceMeters)&&q.distanceMeters>=1&&q.distanceMeters<=(q.provider==='lalamove'&&q.vehicle==='bike'?3000:7000)));
 const distinct=rows.filter(q=>rows.filter(r=>r.quoteId===q.quoteId||r.provider===q.provider&&(q.provider!=='lalamove'||r.vehicle===q.vehicle)).length===1);
 const duration=q=>q.durationMinutes??Number.MAX_SAFE_INTEGER;
 return distinct.filter(q=>vehicle==='all'||q.provider!=='lalamove'||q.vehicle===vehicle).map(({quoteId,provider,vehicle,feeCents,durationMinutes,distanceMeters,expiresAt})=>({quoteId,provider,vehicle,feeCents,durationMinutes,distanceMeters,expiresAt})).sort((a,b)=>sort==='duration'?duration(a)-duration(b)||a.feeCents-b.feeCents:a.feeCents-b.feeCents||duration(a)-duration(b));
}
