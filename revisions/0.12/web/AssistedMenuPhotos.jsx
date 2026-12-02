import React,{useEffect,useState} from 'react';
export const photoBucket='pitacco-assisted-product-photos';
export async function uploadDraftPhoto(client,requestId,file){
 if(!file||!['image/jpeg','image/png','image/webp'].includes(file.type)||!file.size||file.size>10*1024*1024)throw Error('Escolha uma imagem JPG, PNG ou WebP de até 10 MB.');
 const bitmap=await createImageBitmap(file);
 try{
  if(bitmap.width*bitmap.height>40000000)throw Error('Imagem muito grande.');
  const scale=Math.min(1,1200/Math.max(bitmap.width,bitmap.height));
  const canvas=document.createElement('canvas');canvas.width=Math.max(1,Math.round(bitmap.width*scale));canvas.height=Math.max(1,Math.round(bitmap.height*scale));
  const context=canvas.getContext('2d');context.fillStyle='#fff';context.fillRect(0,0,canvas.width,canvas.height);context.drawImage(bitmap,0,0,canvas.width,canvas.height);
  const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',0.85));if(!blob||blob.size>2097152)throw Error('Não foi possível preparar a foto.');
  const path=requestId+'/'+crypto.randomUUID()+'.jpg';
  const r=await client.storage.from(photoBucket).upload(path,blob,{contentType:'image/jpeg',upsert:false});if(r.error)throw r.error;return path;
 }finally{bitmap.close();}
}
export function DraftPhoto({client,path}){
 const [url,setUrl]=useState('');
 useEffect(()=>{let active=true,current='';setUrl('');if(!path)return;
 client.storage.from(photoBucket).download(path).then(r=>{if(active&&!r.error&&r.data){current=URL.createObjectURL(r.data);setUrl(current);}}).catch(()=>{});
 return()=>{active=false;if(current)URL.revokeObjectURL(current);};},[client,path]);
 return path?(url?<img src={url} alt="Foto do produto em revisão" style={{maxWidth:160,maxHeight:160,objectFit:'contain'}}/>:<p>Foto privada indisponível.</p>):null;
}
export async function prepareApprovedPhotos(client,row){
 for(const item of row.catalog_draft||[]){
  if(!item.photo_path)continue;
  if(!item.photo_path.startsWith(row.id+'/')||!/^([0-9a-f-]{36})[.]jpg$/.test(item.photo_path.split('/')[1]||''))throw Error('Foto inválida.');
  const path='products/'+row.store_id+'/'+item.photo_path.split('/')[1];
  const src=await client.storage.from(photoBucket).download(item.photo_path);if(src.error)throw src.error;
  const r=await client.storage.from('pitacco-media').upload(path,src.data,{contentType:'image/jpeg',upsert:false});
  if(r.error){
   // Retry is allowed only when the identical photo was already uploaded.
   const existing=await client.storage.from('pitacco-media').download(path);if(existing.error)throw r.error;
   const hash=async blob=>Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',await blob.arrayBuffer()))).join(',');
   if(await hash(src.data)!==await hash(existing.data))throw Error('Foto existente divergente.');
  }
 }
}
