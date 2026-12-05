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

export function returnConfirmationIssue({items,inspection,decision,loss,partial,note,reference,fault,heard,basis}){
 if(!returnInspectionValid(items,inspection))return 'Confira a condição e a quantidade de todos os itens.';
 if(!['full','partial'].includes(decision))return '';
 if(!inspection.some(i=>i.damaged>0||i.missing>0))return 'Indique o item danificado ou não recebido.';
 const lossCents=returnCents(loss),debitCents=decision==='full'?lossCents:returnCents(partial);
 if(!(lossCents>0))return 'Informe o prejuízo comprovado em reais (ex.: 25,00).';
 if(!(debitCents>0)||debitCents>lossCents)return 'Informe um desconto maior que zero e até o valor do prejuízo.';
 if(String(note??'').trim().length<5)return 'Informe a justificativa (mínimo de 5 caracteres).';
 if(String(reference??'').trim().length<5)return 'Informe a referência da apuração (mínimo de 5 caracteres).';
 if(!['agreement_and_proven_fault','proven_intent','lawful_independent_contract'].includes(basis))return 'Selecione a base legal ou contratual.';
 if(!fault)return 'Confirme a responsabilidade exclusiva comprovada.';
 if(!heard)return 'Confirme que o entregador foi notificado e ouvido.';
 return '';
}

/** Selecting an apt quantity is the manager's explicit assessment of that quantity.
 * The API keeps its existing per-line safety attestation; quarantine is the default.
 */
export function updateReturnCondition(item,condition,quantity,single=false){
 const keys=['eligible','quarantine','damaged','missing'];
 if(!keys.includes(condition))return item;
 const next=single?{...item,...Object.fromEntries(keys.map(k=>[k,k===condition?1:0]))}:{...item,[condition]:quantity};
 return {...next,safety_checked:next.eligible>0};
}

export function returnAutomaticCents(lines,inspection){
 if(!returnInspectionValid(lines,inspection))return null;
 let cents=0;
 for(const line of lines){
  const x=inspection.find(i=>i.line===line.line),qty=x.damaged+x.missing;
  if(!qty)continue;
  if(!Number.isSafeInteger(line.unit_cents)||line.unit_cents<0)return null;
  cents+=line.unit_cents*qty;
  if(!Number.isSafeInteger(cents)||cents>100000000)return null;
 }
 return cents;
}
