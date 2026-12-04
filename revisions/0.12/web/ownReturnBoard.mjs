export function partitionOwnReturns(rows,search=''){
 const valid=(Array.isArray(rows)?rows:[]).filter(r=>r?.delivery_id&&r.order_id&&['requested','returning','at_store','received'].includes(r.state));
 const orderIds=new Set(valid.map(r=>r.order_id));
 const q=String(search).trim().toLocaleLowerCase('pt-BR');
 const shown=valid.filter(r=>!q||[r.public_number,r.customer_name,r.courier_name,...(Array.isArray(r.items)?r.items.map(i=>i.name):[])].join(' ').toLocaleLowerCase('pt-BR').includes(q));
 const rank={at_store:0,requested:1,returning:2};
 return {orderIds,active:shown.filter(r=>r.state!=='received').sort((a,b)=>rank[a.state]-rank[b.state]),received:shown.filter(r=>r.state==='received')};
}
export function returnInspectionValid(items,inspection){
 return Array.isArray(items)&&items.length>0&&Array.isArray(inspection)&&inspection.length===items.length&&items.every(i=>{
  const lines=inspection.filter(x=>x.line===i.line),x=lines[0];if(lines.length!==1)return false;
  const counts=['eligible','quarantine','damaged','missing'].map(k=>x[k]);
  return counts.every(n=>Number.isInteger(n)&&n>=0&&n<=i.quantity)&&counts.reduce((a,b)=>a+b,0)===i.quantity&&(!x.eligible||x.safety_checked===true);
 });
}
export function returnCents(value){const s=String(value??'').trim().replace(',','.');if(!/^\d{1,7}(?:\.\d{1,2})?$/.test(s))return null;const n=Math.round(Number(s)*100);return n<=100000000?n:null;}

export function returnFinancialStatus(row){
 if(row?.state!=='received')return 'not_received';
 if(row.reversed===true&&row.posted===true)return 'reversed';
 if(row.posted===true)return 'posted';
 if(row.withdrawn===true)return 'withdrawn';
 if(row.decision==='waived')return 'waived';
 if(row.decision==='approved_pending_posting')return 'authorized';
 if(row.damage_review_pending===true)return 'undecided';
 return 'not_applicable';
}
export function returnFinancialActions(row){
 const status=returnFinancialStatus(row);
 return {decide:status==='undecided',post:status==='authorized',withdraw:status==='authorized',reverse:status==='posted'};
}

export function returnRestockQuantity(item,inspection,status){
 if(!item?.finished_product_id||status?.enabled!==true||status?.restocked===true||inspection?.safety_checked!==true)return 0;
 const n=inspection.eligible;
 return Number.isInteger(n)&&n>0&&n<=item.quantity?n:0;
}

export function beverageRecoveryQuantity(row){
 if(!row?.product_id)return 0;
 const {confirmed,recovered,available}=row;
 if(![confirmed,recovered,available].every(Number.isInteger)||confirmed<0||recovered<0||available<1||available>20||available!==Math.max(0,confirmed-recovered))return 0;
 return available;
}
