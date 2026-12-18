import {publicOrderNumber} from './orderDisplay.mjs';
import {marketplaceOrderName} from './marketplaceOrderIdentity.mjs';

export const historyLabels={completed:'Concluído',cancelled:'Cancelado',rejected:'Recusado'};
export const historyOrigin=o=>o.source==='proprio'?(String(o.receipt?.point_of_sale)==='true'?'Balcão':'Cardápio digital'):({ifood:'iFood','99food':'99Food',keeta:'Keeta'}[o.source]||o.source||'Loja');
const fmt=new Intl.DateTimeFormat('pt-BR',{timeZone:'America/Sao_Paulo',dateStyle:'short',timeStyle:'short'});
const money=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const validRow=r=>r?.order_data&&typeof r.order_data.id==='string'&&Object.hasOwn(historyLabels,r.order_stage);
const missingV2=e=>e?.code==='PGRST202'||e?.code==='42883';

export async function readHistoryPage(client,storeId,filter,offset=0,limit=50,{allowLegacy=true}={}){
 const args={p_store:storeId,p_from:filter.from,p_to:filter.to,p_status:filter.status,p_origin:filter.origin,p_query:filter.query,p_offset:offset};
 const account=filter.account||'all';
 const result=await client.rpc('pitacco_merchant_order_history_v2',{...args,p_account:account,p_limit:limit});
 if(result.error){
  // Fall back only on an absent RPC, never on an authorization/network/other failure.
  if(!allowLegacy||!missingV2(result.error)||account!=='all'||limit!==50)throw result.error;
  const old=await client.rpc('pitacco_merchant_order_history',args);
  if(old.error)throw old.error;
  if(!Array.isArray(old.data))throw Error('Resposta do histórico não confirmada.');
  const rows=old.data.filter(validRow);
  return {rows:rows.slice(0,limit),more:rows.length>limit,total:null,accounts:[],hasUnidentified:false,legacy:true};
 }
 const data=result.data;
 if(!data||!Number.isSafeInteger(data.total)||data.total<0||!Array.isArray(data.rows)||
  data.rows.length>limit+1||!data.rows.every(validRow)||!Array.isArray(data.accounts)||
  typeof data.has_unidentified!=='boolean')throw Error('Resposta do histórico não confirmada.');
 const accounts=data.accounts.filter(a=>a&&uuid.test(a.connectionId)&&['ifood','99food'].includes(a.provider)&&typeof a.name==='string'&&a.name.trim());
 return {rows:data.rows.slice(0,limit),more:data.rows.length>limit,total:data.total,accounts,hasUnidentified:data.has_unidentified,legacy:false};
}

// A historical account label is not the original brand revision or a print identity.
export function historyBrand(row){
 const o=row.order_data,a=row.history_account;
 const snapshot=marketplaceOrderName(o);
 if(snapshot)return snapshot;
 if(a?.evidence==='legacy_provider_link'&&a.provider===o.source&&['ifood','99food'].includes(a.provider)&&
    uuid.test(a.connectionId)&&typeof a.name==='string'&&a.name.trim())
   return a.name+' (nome atual da conta)';
 return '';
}

export const MAX_EXPORT=5000;
export async function collectHistoryExport(client,storeId,filter){
 const rows=[],seen=new Set();let expected=null;
 for(let offset=0;;offset+=200){
  const page=await readHistoryPage(client,storeId,filter,offset,200,{allowLegacy:false});
  if(expected===null){expected=page.total;if(expected>MAX_EXPORT)throw Error('Selecione um período ou filtro com até 5.000 pedidos para exportar.');}
  if(page.total!==expected||page.rows.some(r=>seen.has(r.order_data.id)))throw Error('O histórico mudou durante a exportação. Tente novamente.');
  for(const r of page.rows){seen.add(r.order_data.id);rows.push(r);}
  if(rows.length>expected||rows.length>MAX_EXPORT)throw Error('A exportação não pôde ser confirmada.');
  if(!page.more)break;
 }
 if(rows.length!==expected)throw Error('O histórico mudou durante a exportação. Tente novamente.');
 return rows;
}

export const reportHeaders=['Pedido','Data e hora','Canal','Marca','Modalidade','Situação','Valor do pedido'];
export function historyReportRows(rows){
 return rows.map(r=>{
  const o=r.order_data;
  const mode=({retirada:'Retirada',loja:'Entrega própria',marketplace:'Entrega parceira'}[o.receipt?.logistics]||'Não informada');
  const n=Number(o.gross);
  return [String(publicOrderNumber(o)),fmt.format(new Date(o.created_at)),historyOrigin(o),
    historyBrand(r)||(['ifood','99food'].includes(o.source)?'Não identificada':'—'),
    mode,r.delivery_data?.completion_without_code_at?'Concluído sem código':historyLabels[r.order_stage],
    o.gross!==null&&o.gross!==undefined&&Number.isFinite(n)?money.format(n):'Não informado'];
 });
}

// Neutralize spreadsheet formulas; quote every text cell and preserve Portuguese UTF-8.
export function csvCell(value){
 let s=String(value??'');
 if(/^[\s\u0000-\u001f]*[=+\-@]|^[\t\r\n]/.test(s))s="'"+s;
 return '"'+s.replaceAll('"','""')+'"';
}
export function historyCsv(rows){
 return '\uFEFF'+[reportHeaders,...historyReportRows(rows)].map(r=>r.map(csvCell).join(';')).join('\r\n')+'\r\n';
}
export function downloadHistoryCsv(rows,filter){
 const blob=new Blob([historyCsv(rows)],{type:'text/csv;charset=utf-8'});
 const url=URL.createObjectURL(blob);
 const link=document.createElement('a');link.href=url;link.download='pitacco-historico-'+filter.from+'-a-'+filter.to+'.csv';
 document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),30000);
}
export function showHistoryPrint(popup,rows,filter){
 const doc=popup.document;
 const add=(tag,value,parent=doc.body)=>{const e=doc.createElement(tag);if(value!==null)e.textContent=value;parent.appendChild(e);return e;};
 doc.title='Pitacco — Histórico de pedidos';
 doc.body.replaceChildren();
 add('style','body{font:12px system-ui,sans-serif;color:#182330;margin:24px} h1{font-size:22px;margin:0 0 8px} table{width:100%;border-collapse:collapse} td,th{text-align:left;border-bottom:1px solid #ddd;padding:7px;overflow-wrap:anywhere} thead{display:table-header-group} tr{break-inside:avoid} @page{size:A4 landscape;margin:12mm}@media print{button{display:none}}',doc.head);
 add('h1','Pitacco — Histórico de pedidos');
 add('p',filter.from.split('-').reverse().join('/')+' a '+filter.to.split('-').reverse().join('/')+' · '+rows.length+' pedidos');
 add('p','Valores dos pedidos; não representam repasses ou saldo financeiro.');
 const button=add('button','Imprimir / Salvar em PDF');button.type='button';button.addEventListener('click',()=>popup.print());
 const table=add('table',null);const head=add('thead',null,table);const tr=add('tr',null,head);for(const title of reportHeaders)add('th',title,tr);
 const body=add('tbody',null,table);for(const row of historyReportRows(rows)){const line=add('tr',null,body);for(const cell of row)add('td',cell,line);}
 popup.focus();
}
