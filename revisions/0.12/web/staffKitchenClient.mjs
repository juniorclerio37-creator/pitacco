// Never access raw orders or finance tables from this workspace.
export async function readStaffKitchen(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_kitchen_orders',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Resposta da cozinha indisponível.');
 return data.filter(row=>row&&typeof row.id==='string'&&typeof row.number==='string'&&['preparing','ready'].includes(row.stage)&&Array.isArray(row.items));
}
export async function markStaffKitchenReady(client,storeId,row){
 if(row?.stage!=='preparing'||row.can_mark_ready!==true||typeof row.id!=='string')throw Error('Ação indisponível.');
 const {error}=await client.rpc('pitacco_staff_mark_own_ready',{p_store:storeId,p_order:row.id});
 if(error)throw error;
}
