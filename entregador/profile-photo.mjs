export const PHOTO_BUCKET="courier-profile-photos";
export const MAX_PHOTO_BYTES=262144;
export function photoPath(userId){
 if(typeof userId!=="string"||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(userId))throw Error("Sessão inválida.");
 return userId.toLowerCase()+"/profile.jpg";
}
export function validatePhotoInput(file){
 if(!file||!["image/jpeg","image/png","image/webp"].includes(file.type)||!Number.isFinite(file.size)||file.size<=0||file.size>12*1024*1024)
  throw Error("Selecione uma foto JPG, PNG ou WebP de até 12 MB.");
}
export function photoCrop(width,height){
 if(!Number.isFinite(width)||!Number.isFinite(height)||width<1||height<1||width*height>40000000)throw Error("Imagem inválida ou muito grande.");
 const size=Math.min(width,height);
 return {x:(width-size)/2,y:(height-size)/2,size};
}
export async function prepareCourierPhoto(file){
 validatePhotoInput(file);
 // Re-encode a centered square, not the original file or its metadata.
 const url=URL.createObjectURL(file);
 try{
  const img=new Image();
  await new Promise((resolve,reject)=>{img.onload=resolve;img.onerror=()=>reject(Error("Não foi possível abrir a foto."));img.src=url;});
  const {x,y,size}=photoCrop(img.naturalWidth,img.naturalHeight);
  const canvas=document.createElement("canvas");canvas.width=512;canvas.height=512;
  const ctx=canvas.getContext("2d");if(!ctx)throw Error("Não foi possível preparar a foto.");
  ctx.fillStyle="#fff";ctx.fillRect(0,0,512,512);
  ctx.drawImage(img,x,y,size,size,0,0,512,512);
  for(const quality of [.86,.72,.58,.42]){
   const blob=await new Promise(resolve=>canvas.toBlob(resolve,"image/jpeg",quality));
   if(blob&&blob.type==="image/jpeg"&&blob.size>0&&blob.size<=MAX_PHOTO_BYTES)return blob;
  }
  throw Error("Não foi possível reduzir a foto. Escolha outra imagem.");
 }finally{URL.revokeObjectURL(url);}
}

export function photoControls({user,busy,loaded,exists}){
 return {label:exists?"Trocar foto":loaded?"Adicionar foto":"Adicionar foto",
 chooseDisabled:!user||!!busy,canRemove:!!user&&!busy&&!!loaded&&!!exists};
}
export function photoObjectMissing(error){
 const code=String(error?.code||error?.error||"").toLowerCase();
 const message=String(error?.message||"").trim().toLowerCase();
 return ["nosuchkey","object_not_found"].includes(code)||/^(object not found|no such key|the resource was not found)$/.test(message);
}
