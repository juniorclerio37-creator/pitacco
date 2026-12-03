import {isStaffOperationalPermissions} from './staffPermissionCatalog.mjs';
// Never infer authorization from user metadata, local storage or a route parameter.
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function parseStaffRoute(value){
 if(value?.mode==='legacy'&&!Object.hasOwn(value,'workspaces'))return {mode:'legacy'};
 if(value?.mode!=='staff'||!Array.isArray(value.workspaces))throw Error('Resposta de autorização inválida.');
 const seen=new Set();
 const workspaces=value.workspaces.map(w=>{
  if(!uuid.test(w?.store_id||'')||typeof w.store_name!=='string'||!isStaffOperationalPermissions(w.permissions)||seen.has(w.store_id))throw Error('Permissões de trabalho inválidas.');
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

// This is a presentation gate, not device attestation. The backend independently
// checks the restricted identity, live session, store and exact capability.
export function staffRouteSurface(route,ordersDevice){
 if(route?.mode==='legacy')return 'legacy';
 if(route?.mode==='staff')return ordersDevice===true?'staff':'blocked-device';
 return 'pending';
}
