const origins=new Set(['proprio','ifood','99food','keeta']);
// Offline is not permission to take over an assigned Windows computer.
export function acceptanceControl(connection,rows){
 const eligible=connection?.printer_computer_bound===false&&['offline','not_detected'].includes(connection?.status);
 if(!eligible)return {editable:false,mode:'unknown'};
 if(!Array.isArray(rows))return {editable:false,mode:'unknown'};
 const enabled=rows.filter(r=>r?.enabled===true&&origins.has(r.source));
 if(!enabled.length||enabled.some(r=>!['automatic','manual'].includes(r.mode)))return {editable:false,mode:'unknown'};
 return {editable:true,mode:enabled.every(r=>r.mode==='automatic')?'automatic':enabled.every(r=>r.mode==='manual')?'manual':'mixed'};
}
export async function loadMobileAcceptance(client,storeId){
 const [connection,settings]=await Promise.all([
  client.rpc('pitacco_windows_connection',{p_store:storeId}),
  client.from('acceptance_settings').select('source,mode,enabled').eq('store_id',storeId)
 ]);
 if(connection.error||settings.error)throw Error('Não foi possível confirmar as configurações da loja.');
 return acceptanceControl(connection.data,settings.data);
}
export async function changeMobileAcceptance({client,storeId,automatic,isActive}){
 if(typeof automatic!=='boolean'||!isActive())throw Error('Operação cancelada.');
 const permission=await client.rpc('is_store_manager',{s:storeId});
 if(permission.error||permission.data!==true||!isActive())throw Error('Acesso não confirmado.');
 const state=await loadMobileAcceptance(client,storeId);
 if(!state.editable||!isActive())throw Error('Controle reservado ao Windows ou configuração indisponível.');
 // This is the SAME store-wide server policy used by the desktop UI.
 // No client accepts an order, claims the print queue or changes device ownership.
 const {error}=await client.rpc('pitacco_set_global_acceptance_mode',{p_store:storeId,p_automatic:automatic});
 if(error)throw error;
 if(!isActive())return null;
 return loadMobileAcceptance(client,storeId);
}
