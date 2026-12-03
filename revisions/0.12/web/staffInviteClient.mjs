// Never put an invitation code in a URL, storage, logs or telemetry.
export const staffJoinPath='/app/?pitacco_staff_join=1';
export function normalizeStaffCode(raw){
 const value=String(raw??'').trim().toLowerCase();
 if(!/^[a-f0-9]{48}$/.test(value))throw Error('Informe o código completo do convite.');
 return value;
}
export function canInviteStaff(row){
 return row?.status==='pending'&&Array.isArray(row.permissions)&&['orders.view','orders.create','delivery.view','catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','couriers.manage','store.settings','loyalty.manage','integrations.manage','staff.manage'].some(p=>row.permissions.includes(p))&&(!row.permissions.some(p=>p.startsWith('orders.')&&p!=='orders.create')||row.permissions.includes('orders.view'))&&(!row.permissions.includes('inventory.manage')||row.permissions.includes('inventory.view'))&&(!row.permissions.some(p=>['delivery.assign','delivery.manage'].includes(p))||row.permissions.includes('delivery.view'))&&(!row.permissions.includes('catalog.manage')||row.permissions.includes('catalog.view'))&&(!row.permissions.includes('finance.manage')||row.permissions.includes('finance.view'))&&(!row.permissions.includes('cash.manage')||row.permissions.includes('cash.view'))&&(!row.permissions.includes('customers.manage')||row.permissions.includes('customers.view'))&&row.permissions.every(p=>['orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage'].includes(p));
}
export async function claimStaffInvite(client,code){
 const {data,error}=await client.rpc('pitacco_claim_staff_invite',{p_code:normalizeStaffCode(code)});
 if(error||data?.status!=='claimed')throw Error('Não foi possível resgatar. Confira o código, a validade e o e-mail confirmado.');
 return data;
}
export async function issueStaffInvite(client,storeId,row){
 if(!canInviteStaff(row))throw Error('Permissões ainda não disponíveis para convite.');
 const {data,error}=await client.rpc('pitacco_issue_staff_invite',{p_store:storeId,p_proposal:row.id,p_revision:row.revision});
 if(error)throw Error('Não foi possível gerar o convite. Atualize o perfil e tente novamente.');
 return {code:normalizeStaffCode(data?.code),expires_at:data?.expires_at};
}
