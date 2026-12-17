// Browser preparation reduces bandwidth; the Edge function independently
// decodes and re-encodes the JPEG before any immutable Storage write.
export async function prepareMarketplaceLogoUpload(file){
 const url=URL.createObjectURL(file);
 try{
  const image=new Image();
  await new Promise((resolve,reject)=>{image.onload=resolve;image.onerror=()=>reject(Error('Imagem inválida.'));image.src=url});
  const w=image.naturalWidth,h=image.naturalHeight;
  if(!w||!h||w>8192||h>8192||w*h>16777216)throw Error('Dimensões do logotipo excedem o limite.');
  const scale=Math.min(1,1024/Math.max(w,h)),canvas=document.createElement('canvas');
  canvas.width=Math.max(1,Math.round(w*scale));canvas.height=Math.max(1,Math.round(h*scale));
  const ctx=canvas.getContext('2d');if(!ctx)throw Error('Não foi possível preparar a imagem.');
  ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(image,0,0,canvas.width,canvas.height);
  const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',0.85));
  if(!blob||blob.size>1048576)throw Error('Imagem preparada excede o limite.');
  const bytes=new Uint8Array(await blob.arrayBuffer());let text='';for(let i=0;i<bytes.length;i+=8192)text+=String.fromCharCode(...bytes.subarray(i,i+8192));
  return btoa(text);
 }finally{URL.revokeObjectURL(url)}
}
export async function saveMarketplaceBrandFromPanel(client,connection,draft){
 if(draft.connectionId!==connection.id||draft.storeId!==connection.store_id||draft.expectedRevision!==connection.revision)throw Error('Conta alterada. Atualize.');
 if(draft.logoAction==='replace'){
  const image=await prepareMarketplaceLogoUpload(draft.preparedLogo.file);
  const r=await client.functions.invoke('marketplace-brand-logo',{body:{action:'replace',store_id:draft.storeId,connection_id:draft.connectionId,revision:draft.expectedRevision,provider:connection.provider,name:draft.name,image}});
  if(r.error||r.data?.connectionId!==connection.id||typeof r.data?.revision!=='string'||r.data.revision===connection.revision)throw Error('Não foi possível confirmar o upload.');
  return r.data;
 }
 const r=await client.rpc('pitacco_marketplace_brand_edit_v2',{p_store:draft.storeId,p_connection:draft.connectionId,p_expected:draft.expectedRevision,p_name:draft.name,p_logo_action:draft.logoAction});
 if(r.error||typeof r.data!=='string'||r.data===connection.revision)throw Error('Não foi possível confirmar a alteração.');
 return {connectionId:connection.id,revision:r.data};
}
