// Fetch only the original logo authorized for this exact print job or order-bound manual copy.
// Never substitute the current store logo or another connection's logo.
async function loadAuthorizedLogo(client,job,manual){
 const r=job?.receipt||{},s=r.marketplace_identity,id=r.marketplace_connection_id;
 if(!client?.functions||typeof document==='undefined'||typeof (manual?job?.order_id:job?.id)!=='string'||typeof job?.store_id!=='string'||typeof id!=='string'||s?.connection_id!==id||!['ifood','99food'].includes(s.provider)||typeof s.logo_revision!=='string'||!s.logo_revision)return null;
 let timeout;
 try{
  const body={action:manual?'read-order':'read',store_id:job.store_id,connection_id:id,revision:s.logo_revision,...(manual?{order_id:job.order_id}:{job_id:job.id})};
  const result=await Promise.race([client.functions.invoke('marketplace-brand-logo',{body}),new Promise(resolve=>{timeout=setTimeout(()=>resolve(null),2500)})]);
  const data=result?.data;
  if(result?.error||data?.connectionId!==id||data?.revision!==s.logo_revision||!['image/jpeg','image/png'].includes(data?.mime)||typeof data?.image!=='string'||data.image.length>7000000||!/^[A-Za-z0-9+/]+={0,2}$/.test(data.image))return null;
  const image=new Image();image.decoding='async';
  const ok=await new Promise(resolve=>{let timer=setTimeout(()=>resolve(false),1500);image.onload=()=>{clearTimeout(timer);resolve(image.naturalWidth>0&&image.naturalHeight>0&&image.naturalWidth<=4096&&image.naturalHeight<=4096)};image.onerror=()=>{clearTimeout(timer);resolve(false)};image.src='data:'+data.mime+';base64,'+data.image});
  return ok?{connectionId:id,revision:s.logo_revision,image}:null;
 }catch{return null}finally{clearTimeout(timeout)}
}

export function loadMarketplaceReceiptLogo(client,job){return loadAuthorizedLogo(client,job,false);}
export function loadMarketplaceOrderReceiptLogo(client,job){return loadAuthorizedLogo(client,job,true);}
