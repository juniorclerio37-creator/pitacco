// Never infer authorization from user metadata, local storage or a route parameter.
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function parseStaffRoute(value){
 if(value?.mode==='legacy'&&!Object.hasOwn(value,'workspaces'))return {mode:'legacy'};
 if(value?.mode!=='staff'||!Array.isArray(value.workspaces))throw Error('Resposta de autorização inválida.');
 const seen=new Set();
 const workspaces=value.workspaces.map(w=>{
  if(!uuid.test(w?.store_id||'')||typeof w.store_name!=='string'||!Array.isArray(w.permissions)||(!['orders.view','orders.create','delivery.view','catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','couriers.manage','store.settings','loyalty.manage','integrations.manage','staff.manage'].some(p=>w.permissions.includes(p)))||(w.permissions.some(p=>typeof p==='string'&&p.startsWith('orders.')&&p!=='orders.create')&&!w.permissions.includes('orders.view'))||w.permissions.some(p=>!['orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage'].includes(p))||(w.permissions.includes('inventory.manage')&&!w.permissions.includes('inventory.view'))||(w.permissions.some(p=>['delivery.assign','delivery.manage'].includes(p))&&!w.permissions.includes('delivery.view'))||(w.permissions.includes('catalog.manage')&&!w.permissions.includes('catalog.view'))||(w.permissions.includes('finance.manage')&&!w.permissions.includes('finance.view'))||(w.permissions.includes('cash.manage')&&!w.permissions.includes('cash.view'))||(w.permissions.includes('customers.manage')&&!w.permissions.includes('customers.view'))||seen.has(w.store_id))throw Error('Permissões de trabalho inválidas.');
  seen.add(w.store_id);
  return {store_id:w.store_id,store_name:w.store_name,permissions:[...w.permissions]};
 });
 return {mode:'staff',workspaces};
}
export async function readStaffRoute(client,signal){
 const {data,error}=await client.rpc('pitacco_staff_session_route').abortSignal(signal);
 if(error)throw error;
 return parseStaffRoute(data);
}
// Once a session has been identified as restricted, it cannot fall back to legacy.
export function applyStaffRoute(previous,next){
 if(previous?.mode==='staff'&&next.mode==='legacy')throw Error('Identidade de funcionário inconsistente.');
 return next;
}
