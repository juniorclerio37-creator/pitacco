// Pure provider adapter: call only for a server-claimed, expired and unpaid Fixo
// invoice. A missing or ambiguous charge is never treated as a cancellation.
// No database changes and no credentials are exposed by this adapter.
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const paymentId=/^pay_[A-Za-z0-9_-]{1,100}$/;
const customerId=/^cus_[A-Za-z0-9_-]{1,100}$/;
const payable=new Set(['PENDING','OVERDUE']);
const paid=new Set(['CONFIRMED','RECEIVED']);
export async function expireAsaasPayment({job,request}){
 if(!uuid.test(job?.invoice_id??'')||!customerId.test(job?.customer_id??'')||!Number.isSafeInteger(job?.amount_cents)||job.amount_cents<=0||typeof request!=='function')return {state:'review_required'};
 const matches=p=>p&&paymentId.test(p.id??'')&&p.customer===job.customer_id&&p.externalReference==='pitacco:invoice:'+job.invoice_id&&typeof p.value==='number'&&Math.abs(p.value*100-job.amount_cents)<0.000001;
 let id=job.payment_id;
 try{
  if(id==null){
   // Recover an existing charge only. Never create one or infer absence from an empty list.
   const list=await request('/payments?limit=100&externalReference='+encodeURIComponent('pitacco:invoice:'+job.invoice_id),'GET');
   if(!Array.isArray(list?.data)||list.hasMore!==false||list.data.length!==1||!matches(list.data[0]))return {state:'review_required'};
   id=list.data[0].id;
  }
  if(!paymentId.test(id))return {state:'review_required'};
  const path='/payments/'+encodeURIComponent(id);
  const item=await request(path,'GET');
  if(!matches(item)||item.id!==id)return {state:'review_required'};
  if(paid.has(item.status))return {state:'paid',payment_id:id};
  if(item.subscription||item.installment)return {state:'review_required',payment_id:id};
  if(item.deleted===true&&payable.has(item.status))return {state:'deleted',payment_id:id};
  if(item.deleted!==false||!payable.has(item.status)||item.subscription||item.installment)return {state:'review_required'};
  // An inconclusive earlier DELETE is reconciled with GET, not repeated blindly.
  if(job.delete_attempted===true)return {state:'review_required',payment_id:id};
  if(typeof job.beforeDelete!=='function'||await job.beforeDelete(id)!==true)return {state:'review_required',payment_id:id};
  let deletion;
  try{deletion=await request(path,'DELETE')}catch{return {state:'uncertain',payment_id:id}}
  if(deletion?.id!==id||deletion?.deleted!==true)return {state:'uncertain',payment_id:id};
  const verified=await request(path,'GET');
  if(!matches(verified)||verified.id!==id)return {state:'uncertain',payment_id:id};
  if(paid.has(verified.status))return {state:'paid',payment_id:id};
  return verified.deleted===true&&payable.has(verified.status)?{state:'deleted',payment_id:id}:{state:'uncertain',payment_id:id};
 }catch{return {state:'uncertain',...(paymentId.test(id??'')?{payment_id:id}:{})}}
}
