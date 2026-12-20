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

// Presentation of the production marketplace accounts; independent from
// the generic release registry. Only the server-confirmed verified scope
// establishes active status, never a pending request or a sandbox account.
export const merchantHubProviderVisible=id=>id!=='keeta';
export function merchant99FoodSummary(accounts,reviews,storeId){
 if(!Array.isArray(accounts)||!Array.isArray(reviews)||typeof storeId!=='string')return null;
 const ids=new Set(),slots=new Set(),reviewById=new Map();
 for(const a of accounts){
  if(!a||a.store_id!==storeId||a.provider!=='99food'||typeof a.id!=='string'||!a.id||ids.has(a.id)||!Number.isInteger(a.slot)||a.slot<1||a.slot>3||slots.has(a.slot)||!['authorized','paused','pending'].includes(a.state))return null;
  ids.add(a.id);slots.add(a.slot);
 }
 for(const r of reviews){
  if(!r||!ids.has(r.id)||reviewById.has(r.id))return null;
  reviewById.set(r.id,r);
 }
 const active=accounts.filter(a=>a.state==='authorized'&&reviewById.get(a.id)?.verified===true&&reviewById.get(a.id)?.scope_enabled===true).length;
 const paused=accounts.filter(a=>a.state==='paused'||a.state==='authorized'&&reviewById.get(a.id)?.verified===true&&reviewById.get(a.id)?.scope_enabled===false).length;
 const pending=accounts.filter(a=>a.state==='pending'&&!['rejected','expired','invite_failed'].includes(reviewById.get(a.id)?.review_state)).length;
 const state=active?'active':pending?'pending':paused===accounts.length&&paused?'paused':accounts.length?'attention':'empty';
 return {state,active,total:accounts.length};
}
