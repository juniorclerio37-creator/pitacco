import React,{useEffect,useRef,useState} from 'react';
import {Search,CalendarDays,History,ChevronLeft,ChevronRight} from 'lucide-react';
import {businessDay} from './dailyOrders.mjs';
import {publicOrderNumber,orderAddress,historyCustomer} from './orderDisplay.mjs';
import {receiptItems} from './receiptItems.mjs';
import OrderDetails from './OrderDetails.jsx';
import './order-history.css';
import {marketplaceOrderName} from './marketplaceOrderIdentity.mjs';
import {historyLabels as labels,historyOrigin as origin,readHistoryPage,collectHistoryExport,downloadHistoryCsv,showHistoryPrint,MAX_EXPORT} from './merchantHistoryV2.mjs';
const fmt=new Intl.DateTimeFormat('pt-BR',{timeZone:'America/Sao_Paulo',dateStyle:'short',timeStyle:'short'});
const money=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const defaults=()=>({from:businessDay(Date.now()-6*86400000),to:businessDay(),status:'all',origin:'all',query:'',account:'all'});
const PAGE=50;
const address=(o,d)=>orderAddress(d?.address)||orderAddress(o.receipt?.address||o.receipt?.delivery_address);
export default function OrderHistory({client,storeId}){
 const [draft,setDraft]=useState(defaults),[filter,setFilter]=useState(defaults),[page,setPage]=useState(0),[rows,setRows]=useState([]),[more,setMore]=useState(false),[loading,setLoading]=useState(true),[error,setError]=useState(''),[selected,setSelected]=useState(null),[revision,setRevision]=useState(0);
 const [courierName,setCourierName]=useState('');
 const [meta,setMeta]=useState({total:null,accounts:[],hasUnidentified:false,legacy:false}),[exporting,setExporting]=useState(false),[exportError,setExportError]=useState('');
 const exportLock=useRef(false),scope=useRef(null),mounted=useRef(true);
 useEffect(()=>{mounted.current=true;return()=>{mounted.current=false}},[]);
 scope.current={storeId,filter};
 useEffect(()=>{let live=true;setCourierName('');const id=selected?.delivery_data?.courier_id;if(id)client.from('couriers').select('name').eq('store_id',storeId).eq('id',id).maybeSingle().then(({data,error})=>{if(live&&!error)setCourierName(data?.name||'')}).catch(()=>{});return()=>{live=false}},[client,storeId,selected]);
 const change=(key,value)=>setDraft(d=>({...d,[key]:value,...(key==='origin'?{account:'all'}:{})}));
 useEffect(()=>{
  let live=true;setLoading(true);setError('');setExportError('');setRows([]);setMore(false);setSelected(null);setMeta(m=>m.storeId===storeId?{...m,total:null}:{total:null,accounts:[],hasUnidentified:false,legacy:false,storeId});
  readHistoryPage(client,storeId,filter,page*PAGE,PAGE)
  .then(result=>{if(!live)return;setRows(result.rows);setMore(result.more);setMeta({...result,storeId})})
  .catch(e=>{if(live)setError(e.message||'Não foi possível carregar o histórico.')})
  .finally(()=>{if(live)setLoading(false)});
  return()=>{live=false};
 },[client,storeId,filter,page,revision]);
 function submit(e){e.preventDefault();if(!draft.from||!draft.to||draft.to<draft.from||(Date.parse(draft.to)-Date.parse(draft.from))/86400000>366){setError('Selecione um período válido de até 367 dias.');return;}setPage(0);setFilter({...draft});}
 function reset(){const f=defaults();setDraft(f);setFilter(f);setPage(0)}
 const accountOptions=meta.accounts.filter(a=>draft.origin==='all'||a.provider===draft.origin);
 async function exportHistory(kind){
  if(exportLock.current||loading||meta.legacy||meta.total===null||meta.total===0)return;
  if(meta.total>MAX_EXPORT){setExportError('Selecione um período ou filtro com até 5.000 pedidos para exportar.');return;}
  exportLock.current=true;setExporting(true);setExportError('');let popup=null;
  const requestedStore=storeId,requestedFilter=filter;
  try{
   if(kind==='pdf'){popup=window.open('','_blank','width=900,height=680');if(!popup)throw Error('Permita a abertura de uma nova janela para gerar o PDF.');popup.document.body.textContent='Preparando histórico…';}
   const results=await collectHistoryExport(client,requestedStore,requestedFilter);
   if(!mounted.current||scope.current.storeId!==requestedStore||scope.current.filter!==requestedFilter)throw Error('Os filtros mudaram. Solicite a exportação novamente.');
   if(kind==='pdf')showHistoryPrint(popup,results,requestedFilter);else downloadHistoryCsv(results,requestedFilter);
  }catch(e){if(popup&&!popup.closed)popup.close();if(mounted.current)setExportError(e?.message||'Não foi possível exportar o histórico.');}
  finally{exportLock.current=false;if(mounted.current)setExporting(false);}
 }
 return <section className="order-history" aria-label="Histórico de pedidos">
 <header className="history-heading"><History size={25}/><div><h2>Histórico de pedidos</h2><p>Consulte os pedidos concluídos, cancelados e recusados da sua loja.</p></div></header>
 <form className="history-filters" onSubmit={submit}>
 <label>Data inicial<input required type="date" value={draft.from} max={draft.to} onChange={e=>change('from',e.target.value)}/></label>
 <label>Data final<input required type="date" value={draft.to} min={draft.from} onChange={e=>change('to',e.target.value)}/></label>
 <label>Situação<select value={draft.status} onChange={e=>change('status',e.target.value)}><option value="all">Todos os encerrados</option><option value="completed">Concluídos</option><option value="cancelled">Cancelados e recusados</option></select></label>
 <label>Origem<select value={draft.origin} onChange={e=>change('origin',e.target.value)}>{[['all','Todas as plataformas'],['cardapio','Cardápio digital'],['balcao','Balcão'],['ifood','iFood'],['99food','99Food'],['keeta','Keeta']].map(([id,label])=><option key={id} value={id}>{label}</option>)}</select></label>
 <label>Conta / marca<select value={draft.account} disabled={loading||meta.legacy||!['all','ifood','99food'].includes(draft.origin)} onChange={e=>change('account',e.target.value)}><option value="all">Todas as contas</option>{accountOptions.map(a=><option key={a.connectionId} value={a.connectionId}>{a.provider==='ifood'?'iFood':'99Food'} · {a.name}</option>)}{(meta.hasUnidentified||draft.account==='unidentified')&&<option value="unidentified">Marca não identificada</option>}{draft.account!=='all'&&draft.account!=='unidentified'&&!accountOptions.some(a=>a.connectionId===draft.account)&&<option value={draft.account}>Conta selecionada</option>}</select></label>
 <label className="history-search">Buscar pedido, cliente ou telefone<div><Search size={16}/><input maxLength={100} value={draft.query} onChange={e=>change('query',e.target.value)} placeholder="Número, nome ou telefone"/></div></label>
 <div className="history-filter-actions"><button type="button" className="secondary" onClick={reset}>Limpar</button><button type="submit" className="primary">Filtrar pedidos</button></div>
 </form>
 {meta.legacy&&<p className="notice" role="status">A consulta atual continua disponível. Filtro por marca, total e exportação serão liberados após a atualização do servidor.</p>}
 {exportError&&<p className="notice error" role="alert">{exportError}</p>}
 {error&&<p className="notice error" role="alert">{error} <button className="secondary" type="button" onClick={()=>setRevision(n=>n+1)}>Tentar novamente</button></p>}
 <div className="history-results"><div className="history-results-heading"><h3>Resultados{meta.total!==null?' · '+meta.total+' pedido(s)':''}</h3><span><CalendarDays size={14}/> {filter.from.split('-').reverse().join('/')} a {filter.to.split('-').reverse().join('/')}</span></div>
 <div className="history-export-actions"><button type="button" className="secondary" onClick={()=>exportHistory('csv')} disabled={loading||exporting||meta.legacy||!meta.total}>Exportar CSV (Excel)</button><button type="button" className="secondary" onClick={()=>exportHistory('pdf')} disabled={loading||exporting||meta.legacy||!meta.total}>Imprimir / PDF</button>{exporting&&<span role="status">Preparando exportação…</span>}</div>
 {loading?<p role="status">Carregando pedidos…</p>:!rows.length?<p role="status">Nenhum pedido encontrado neste período.</p>:<div className="history-table-wrap"><table className="history-table"><thead><tr><th>Pedido</th><th>Cliente e contato</th><th>Modalidade / endereço</th><th>Origem</th><th>Data e hora</th><th>Total</th><th>Situação</th><th>Ação</th></tr></thead><tbody>{rows.map(row=>{const o=row.order_data;return <tr key={o.id}><td><b>#{publicOrderNumber(o)}</b></td><td><b>{historyCustomer(o,row.delivery_data).name}</b><span className="history-contact">{historyCustomer(o,row.delivery_data).phoneLabel}</span></td><td className="history-address">{o.receipt?.logistics==='retirada'?'Retirada na loja':address(o,row.delivery_data)||'Endereço não registrado'}</td><td>{origin(o)}{marketplaceOrderName(o)&&<span className="history-contact">{marketplaceOrderName(o)}</span>}</td><td>{fmt.format(new Date(o.created_at))}</td><td>{money.format(Number(o.gross||0))}</td><td><span className="history-status" data-stage={row.order_stage}>{row.delivery_data?.completion_without_code_at?'Concluído sem código':labels[row.order_stage]||row.order_stage}</span></td><td><button type="button" className="secondary" onClick={()=>setSelected(row)}>Ver detalhes</button></td></tr>})}</tbody></table></div>}
 <footer className="history-pages"><span>Página {page+1} · {rows.length} pedido(s) exibidos{meta.total!==null?' de '+meta.total:''}</span><button type="button" className="secondary" disabled={loading||page===0} onClick={()=>setPage(n=>n-1)}><ChevronLeft size={16}/> Anterior</button><button type="button" className="secondary" disabled={loading||!more} onClick={()=>setPage(n=>n+1)}>Próxima <ChevronRight size={16}/></button></footer></div>
 {selected&&<OrderDetails key={selected.order_data.id} order={selected.order_data} delivery={selected.delivery_data} historyMode={true} courierName={courierName} localizer={null} number={publicOrderNumber(selected.order_data)} stage={selected.order_stage} stageLabel={labels[selected.order_stage]||selected.order_stage} origin={origin(selected.order_data)} items={receiptItems(selected.order_data.receipt)} modifiers={mods=>Array.isArray(mods)?mods.map(m=>typeof m==='string'?m:m?.name?((Number(m.quantity)||1)+' × '+m.name):'').filter(Boolean).join(', '):''} deliveryBadge={<span>{selected.order_data.receipt?.logistics==='retirada'?'Retirada na loja':'Entrega'}</span>} onClose={()=>setSelected(null)} actions={<button type="button" className="secondary" onClick={()=>setSelected(null)}>Fechar</button>}><p>Data do pedido: {fmt.format(new Date(selected.order_data.created_at))}</p>{selected.reason&&<p className="notice">Motivo registrado: {selected.reason}</p>}</OrderDetails>}
 </section>
}
