import React,{useEffect,useState} from 'react';
const money=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const label={ifood:'iFood','99food':'99Food'};
export default function MarketplaceAccountReport({client,storeId,start,end}){
 const [rows,setRows]=useState(null),[filter,setFilter]=useState('all');
 useEffect(()=>{let active=true;setRows(null);setFilter('all');
  Promise.resolve(client.rpc('pitacco_marketplace_account_report_v2',{p_store:storeId,p_start:start,p_end:end})).then(r=>{
   if(active&&!r.error&&Array.isArray(r.data))setRows(r.data);
  }).catch(()=>{});return()=>{active=false};
 },[client,storeId,start,end]);
 if(!rows||!rows.length)return null;
 const key=r=>r.provider+':'+(r.connection_id||'unmapped');
 const selected=filter==='all'?rows:rows.filter(r=>key(r)===filter);
 return <section aria-label="Vendas por conta de marketplace">
  <h4>Vendas por conta de marketplace</h4>
  <p>Detalhamento dos valores já incluídos no relatório geral. Não somar novamente. Vendas registradas não representam recebimentos confirmados; taxas e comissões mantêm as regras existentes.</p>
  <label>Conta<select value={filter} onChange={e=>setFilter(e.target.value)}><option value="all">Todas as contas</option>
   {rows.map(r=><option key={key(r)} value={key(r)}>{label[r.provider]} · {r.name}</option>)}</select></label>
  <div style={{overflowX:'auto'}}><table><thead><tr><th>Canal / conta</th><th>Pedidos aceitos</th><th>Vendas registradas</th><th>Taxas registradas</th><th>Pendentes</th></tr></thead>
   <tbody>{selected.map(r=><tr key={key(r)}><td>{label[r.provider]} · {r.name}</td><td>{r.sales_count}</td><td>{money.format(r.sales)}</td><td>{money.format(r.fees)}</td><td>{r.pending_count} · {money.format(r.pending)}</td></tr>)}</tbody></table></div>
 </section>
}
