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
