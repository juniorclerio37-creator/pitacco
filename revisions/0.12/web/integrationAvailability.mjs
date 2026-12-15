// Shared release policy. The server must independently enforce this policy for every operation.
const merchantProviders=new Set(['ifood','99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp']);
export function merchantIntegrationState(record){
 if(!record||!merchantProviders.has(record.provider))return 'hidden';
 if(record.connector_ready!==true||record.production_approved!==true)return record.connected===true?'paused':'hidden';
 // A paused service retains its existing connections for diagnostics and reconciliation.
 if(record.platform_enabled!==true)return record.connected===true?'paused':'hidden';
 if(record.store_eligible!==true)return record.connected===true?'paused':'hidden';
 if(record.connected!==true)return 'available';
 if(record.credentials_verified!==true)return 'attention';
 return record.store_enabled===true?'active':'connected';
}
export function canStartIntegrationOperation(record){
 return merchantIntegrationState(record)==='active';
}
export function merchantIntegrationCatalog(rows){
 if(!Array.isArray(rows))return [];
 return rows.flatMap(row=>{
  const state=merchantIntegrationState(row);
  // Explicitly project only nonsecret state; never forward arbitrary server fields.
  return state==='hidden'?[]:[{provider:row.provider,state,...(Number.isSafeInteger(row.revision)&&row.revision>0?{revision:row.revision,enabled:row.store_enabled===true}:{})}];
 });
}


// Presentation only: the server must enforce the same capacity transactionally.
const merchantId=value=>typeof value==='string'&&/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value)?value.toLowerCase():null;
export function ifoodConnectionCapacity(rows,requests){
 if(!Array.isArray(rows)||!Array.isArray(requests))return null;
 const linked=new Map(),pending=new Set();
 for(const row of rows){
  if(row?.test_only===true)continue;
  const id=merchantId(row?.merchant_id);
  if(!id||row.test_only!==false||typeof row.enabled!=='boolean'||linked.has(id))return null;
  linked.set(id,row.enabled);
 }
 for(const row of requests){
  if(!['pending','awaiting','active','rejected'].includes(row?.state))return null;
  const id=merchantId(row.merchant_id);
  if(!id)return null;
  if(['pending','awaiting'].includes(row.state))pending.add(id);
 }
 const occupied=new Set([...linked.keys(),...pending]);
 return {linked:linked.size,pending:[...pending].filter(id=>!linked.has(id)).length,
  occupied:occupied.size,available:Math.max(0,3-occupied.size),
  canRequest(value){const id=merchantId(value);return !!id&&!linked.get(id)&&
   (occupied.has(id)||occupied.size<3);}
 };
}
