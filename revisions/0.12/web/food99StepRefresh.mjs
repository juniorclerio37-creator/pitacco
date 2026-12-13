// Read-only, bounded exact-order confirmation. No provider mutations,
// no inferred status and no credentials. RLS still applies to the client.
const sandbox=o=>o?.source==='99food'&&o.receipt?.provider_sandbox===true&&o.receipt?.is_test===true&&o.receipt?.test===true&&o.receipt?.environment==='sandbox'&&o.receipt?.logistics==='loja';
const production=o=>o?.source==='99food'&&o.receipt?.provider_sandbox===false&&o.receipt?.is_test===false&&o.receipt?.test===false&&o.receipt?.environment==='production'&&['loja','marketplace','retirada'].includes(o.receipt?.logistics);
const scoped=o=>sandbox(o)||production(o);
const same=(a,b)=>((sandbox(a)&&sandbox(b))||(production(a)&&production(b)))&&a.receipt.logistics===b.receipt.logistics&&a.receipt.external_order_id===b.receipt.external_order_id&&a.id===b.id&&a.store_id===b.store_id&&a.request_id===b.request_id;
const terminal=o=>['cancelled','rejected','completed'].includes(o?.status)||o?.preparation_status==='completed';
export function confirmedStep(order,scope,action){
 if(!scoped(order)||order.id!==scope.id||order.store_id!==scope.storeId||terminal(order)||order.status!=='accepted')return false;
 if(action==='confirm')return order.receipt.provider_status===200&&order.preparation_status==='preparing'&&(!production(order)||Boolean(order.receipt.provider_accept_confirmed_at));
 if(action==='ready')return (production(order)?[200,400,500].includes(order.receipt.provider_status)&&Boolean(order.receipt.provider_ready_confirmed_at):[400,500].includes(order.receipt.provider_status))&&order.preparation_status==='ready';
 return false;
}
export function mergeConfirmedStep(rows,fresh,scope,action){
 if(!confirmedStep(fresh,scope,action))return rows;
 return rows.map(old=>{
  if(!same(old,fresh)||terminal(old))return old;
  if(action==='confirm'&&old.status==='pending'&&old.receipt.provider_status===100)return fresh;
  if(action==='ready'&&((old.status==='accepted'&&old.preparation_status==='preparing'&&old.receipt.provider_status===200)||(old.status==='pending'&&old.receipt.provider_status===100)))return fresh;
  return old;
 });
}
// An older full-board read must not briefly move back a card that a later
// exact read already confirmed. Only protect reads started before that
// confirmation; subsequent complete reads are authoritative again.
export function preserveNewerStep(rows,confirmed,startedAt){
 let out=rows;
 for(const [id,entry] of confirmed){
  if(entry.at<=startedAt){confirmed.delete(id);continue;}
  out=mergeConfirmedStep(out,entry.row,entry.scope,entry.action);
 }
 return out;
}
export async function watchConfirmedStep({scope,action,read,active=()=>true,wait=ms=>new Promise(r=>setTimeout(r,ms)),attempts=16}){
 for(let i=0;i<attempts;i++){
  if(!active())return null;
  let row;
  try{row=await read(scope);}catch{/* Temporary read failure is not confirmation. */}
  if(!active())return null;
  if(confirmedStep(row,scope,action))return row;
  if(scoped(row)&&row.id===scope.id&&row.store_id===scope.storeId&&terminal(row))return null;
  if(i+1<attempts)await wait(1000);
 }
 return null;
}
