export const KITCHEN_SECTOR='pitacco_cozinha';
export const isKitchenJob=job=>job?.sector===KITCHEN_SECTOR;
const clean=v=>typeof v==='string'||typeof v==='number'?String(v).replace(/[\x00-\x1f\x7f]/g,' ').replace(/\s+/g,' ').trim():'';
const first=(...v)=>v.map(clean).find(Boolean)||'';
const qty=v=>Number.isFinite(Number(v))&&Number(v)>0?Number(v):1;
const options=v=>['options','complements','additions','modifiers'].flatMap(k=>Array.isArray(v?.[k])?v[k]:[]);
// Only preparation fields are used, never the original receipt text, customer,
// address, general mixed-purpose notes, prices, payment, QR or delivery data.
export function kitchenReceiptRows(job){
 const r=job?.receipt;
 if(!r||typeof r!=='object')throw Error('Dados da cozinha indisponíveis');
 const number=first(r.external_order_number,r.marketplace_order_number,r.original_order_number,r.display_number,r.order_number,r.number,r.display_id,job.order_id?.slice(0,8));
 const rows=[{text:'COZINHA',kind:'title'},{text:'PEDIDO '+(number||'Sem número'),kind:'title'},{kind:'rule'}];
 // Marketplace order numbers may repeat across accounts. Use only the
 // immutable account identity captured with this order, never today's brand.
 const identity=r.marketplace_identity,connection=r.marketplace_connection_id;
 const provider=first(r.source,job.source,r.platform,r.marketplace,job.platform).toLowerCase();
 if(['ifood','99food'].includes(provider)&&typeof connection==='string'&&connection&&identity?.connection_id===connection&&identity.provider===provider&&typeof identity.name==='string'&&clean(identity.name)){
  rows.splice(1,0,{text:clean(identity.name),kind:'title'},{text:provider==='ifood'?'iFood':'99Food',kind:'title'});
 }
 if(r.merchant_sale_mode==='mesa'&&clean(r.local_service_label))rows.splice(2,0,{text:(r.local_service_kind==='comanda'?'COMANDA: ':'MESA: ')+clean(r.local_service_label),kind:'title'});
 if(job.test===true)rows.unshift({text:'TESTE DE IMPRESSÃO',kind:'title'});
 function note(v,depth=0){const value=clean(v);if(value)rows.push({text:'Obs.: '+value,kind:'note',depth})}
 function mod(v,depth=1){if(depth>8)return;const m=typeof v==='string'?{name:v}:v;if(!m||typeof m!=='object')return;const name=first(m.name,m.title,m.label,m.option?.name);
  const group=first(m.group,m.group_name);
  const fraction=group==='Sabor'&&Number.isInteger(m.numerator)&&Number.isInteger(m.denominator)&&m.numerator>0&&m.denominator>=m.numerator;
  const label=fraction?'Sabor '+m.numerator+'/'+m.denominator+': ':['Tamanho','Borda','Massa'].includes(group)?group+': ':qty(m.quantity??m.qty??1)+'x ';
  if(name)rows.push({text:label+name,kind:'modifier',depth});
  options(m).forEach(x=>mod(x,depth+1));note(m.kitchen_notes??m.preparation_notes??m.notes,depth);
 }
 for(const item of Array.isArray(r.items)?r.items:[]){
  if(!item||typeof item!=='object')continue;
  rows.push({text:qty(item.quantity??item.qty??1)+'x '+first(item.name,item.title,'Produto'),kind:'item'});
  options(item).forEach(x=>mod(x));
  note(item.kitchen_notes??item.preparation_notes??item.notes);
  rows.push({kind:'rule'});
 }
 note(r.kitchen_notes??r.preparation_notes??r.cooking_notes);
 return rows;
}
export function kitchenReceiptText(job,width=80){
 const n=Number(width)===58?30:44;
 return kitchenReceiptRows(job).flatMap(row=>{
  if(row.kind==='rule')return ['-'.repeat(n)];
  const indent=' '.repeat(Math.min(6,(row.depth||0)*2)),max=n-indent.length;
  let lines=[],line='';
  for(let word of row.text.split(' ')){
   if(line&&line.length+1+word.length>max){lines.push(line);line=''}
   while(word.length>max){lines.push(word.slice(0,max));word=word.slice(max)}
   if(word)line=line?line+' '+word:word;
  }
  if(line)lines.push(line);
  return lines.map(x=>row.kind==='title'?' '.repeat(Math.floor((n-x.length)/2))+x:indent+x);
 }).join('\n')+'\n\n';
}
