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

export async function readStaffHistory(client,storeId,signal){
 const {data,error}=await client.rpc('pitacco_staff_order_history',{p_store:storeId}).abortSignal(signal);
 if(error)throw error;
 if(!Array.isArray(data))throw Error('Histórico indisponível.');
 return data.filter(row=>row&&typeof row.id==='string'&&typeof row.number==='string'&&
 ['cancelled','rejected','accepted'].includes(row.status)&&
 (row.status!=='accepted'||row.stage==='completed')).map(row=>({
 id:row.id,number:row.number,source:row.source,status:row.status,stage:row.stage,created_at:row.created_at
 }));
}
