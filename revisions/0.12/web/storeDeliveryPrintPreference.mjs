export async function getStoreDeliveryPrint(client,storeId){
 if(!client||!storeId)throw Error('Loja indisponível.');
 const {data,error}=await client.rpc('pitacco_store_delivery_print_status',{p_store:storeId});
 if(error)throw error;
 if(typeof data!=='boolean')throw Error('Preferência de impressão indisponível.');
 return data;
}
export async function setStoreDeliveryPrint(client,storeId,enabled){
 if(typeof enabled!=='boolean')throw Error('Preferência inválida.');
 const {data,error}=await client.rpc('pitacco_set_store_delivery_print',{p_store:storeId,p_enabled:enabled});
 if(error)throw error;
 if(data!==enabled)throw Error('Alteração não confirmada.');
 return data;
}
// Failure to read an optional alert must not stop an existing print queue.
export async function readStoreDeliveryPrintForJob(client,storeId){
 try{return await getStoreDeliveryPrint(client,storeId)}catch{return false}
}
