// No reprint_order, queue claim or ownership change: read the authorized order and send once locally.
export function manualCopyJob(order,storeId,displayNumber,storeName){
 if(!order||order.store_id!==storeId||order.status!=='accepted'||!order.id||!Array.isArray(order.receipt?.items)||!order.receipt.items.length)throw Error('Pedido não disponível para segunda via.');
 return {order_id:order.id,store_id:storeId,sector:'balcao',manualCopy:true,receipt:{...order.receipt,
 scheduled_for:order.scheduled_for||order.receipt.scheduled_for,
 scheduled_release_at:order.scheduled_release_at||order.receipt.scheduled_release_at,
 display_number:displayNumber||order.receipt.display_number,
 store_name:storeName||order.receipt.store_name,source:order.source||order.receipt.source,
 created_at:order.created_at||order.receipt.created_at,total:order.receipt.total??order.gross,
 customer_name:order.receipt.customer_name||order.receipt.customer}};
}
export async function sendManualCopy({client,storeId,orderId,displayNumber,storeName,requestId,call,render,isActive,options={},prepareOptions=async()=>options}){
 if(!isActive())throw Error('Operação cancelada.');
 const permission=await client.rpc('is_store_manager',{s:storeId});
 if(permission.error||permission.data!==true||!isActive())throw Error('Acesso à loja não confirmado.');
 const result=await client.from('orders').select('*').eq('store_id',storeId).eq('id',orderId).maybeSingle();
 if(result.error)throw result.error;
 const job=manualCopyJob(result.data,storeId,displayNumber,storeName);
 const routes=await call('routes',{storeId});
 if(!routes?.balcao?.address)throw Error('Configure e teste a impressora principal antes de emitir a segunda via.');
 const width=routes.balcao.width===58?58:80;
 const artwork=await prepareOptions(job);
 if(!isActive())throw Error('Operação cancelada.');
 const raster=render(job,width,artwork);
 if(!isActive())throw Error('Operação cancelada.');
 // No automatic retry even when the bridge times out: delivery of bytes is uncertain.
 try{return await call('manualCopy',{storeId,sector:'balcao',requestId,raster});}
 catch{return 'uncertain';}
}
