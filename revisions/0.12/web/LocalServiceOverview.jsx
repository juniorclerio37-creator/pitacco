import React,{useEffect,useState,useRef} from 'react';
import {Utensils,RefreshCw} from 'lucide-react';
const money=n=>Number(n||0).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const date=v=>v?new Date(v).toLocaleString('pt-BR'):'';
export default function LocalServiceOverview({client,storeId,onClose,onSettings}){
 const [overview,setOverview]=useState(null),[selected,setSelected]=useState(null),[detail,setDetail]=useState(null),[offset,setOffset]=useState(0),[attempt,setAttempt]=useState(0),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const active=useRef(false),lock=useRef(false);
 useEffect(()=>{active.current=true;return()=>{active.current=false}},[]);
 useEffect(()=>{let live=true;setOverview(null);setError('');
  client.rpc('pitacco_local_service_overview',{p_store:storeId}).then(({data,error})=>{if(!live)return;if(error||!Array.isArray(data?.tables)||!Array.isArray(data?.standalone)){setError('Não foi possível carregar mesas e comandas.');return}setOverview(data)}).catch(()=>{if(live)setError('Não foi possível carregar mesas e comandas.')});
  return()=>{live=false};
 },[client,storeId,attempt]);
 useEffect(()=>{let live=true;setDetail(null);if(!selected)return;
  client.rpc('pitacco_local_service_tab_detail',{p_store:storeId,p_tab:selected,p_offset:offset}).then(({data,error})=>{if(!live)return;if(error||!Array.isArray(data?.orders)||data.id!==selected){setError('Não foi possível carregar a comanda.');return}setDetail(data)}).catch(()=>{if(live)setError('Não foi possível carregar a comanda.')});
  return()=>{live=false};
 },[client,storeId,selected,offset,attempt]);
 async function cancelEmpty(){if(lock.current||!detail||detail.id!==selected||detail.status!=='open'||Number(detail.orders_count)!==0||!window.confirm('Cancelar esta comanda vazia?'))return;
  lock.current=true;setBusy(true);setError('');
  try{const {error}=await client.rpc('pitacco_local_service_cancel_empty',{p_store:storeId,p_tab:selected});if(error)throw error;if(active.current){setSelected(null);setAttempt(n=>n+1)}}
  catch(e){if(active.current)setError(e.message||'Não foi possível cancelar.')}
  finally{lock.current=false;if(active.current)setBusy(false)}
 }
 function choose(t){if(!t.tab_id)return;setSelected(t.tab_id);setOffset(0);setError('')}
 const all=overview?[...overview.tables,...overview.standalone]:[];
 return <section className="panel" aria-label="Gerenciar mesas e comandas">
 <div className="line"><h3><Utensils size={20}/> Mesas e comandas</h3><button type="button" className="secondary" onClick={onClose} disabled={busy}>Voltar ao Novo Pedido</button></div>
 <div className="line"><button type="button" className="secondary" onClick={onSettings} disabled={busy}>Configurar</button><button type="button" className="secondary" disabled={busy} onClick={()=>setAttempt(n=>n+1)}><RefreshCw size={16}/> Atualizar</button></div>
 {error&&<p role="alert">{error}</p>}
 {overview&&!overview.enabled&&<p>Atendimento local desativado nesta loja. Habilite na configuração.</p>}
 {overview?.enabled&&<><p>{all.filter(t=>t.tab_id).length} comandas abertas · {overview.tables.filter(t=>!t.tab_id).length} mesas livres</p>
 <div className="mn-local-table-grid">{all.map(t=><button key={t.id} type="button" className={'mn-local-table '+(t.tab_id?'occupied':'free')} disabled={!t.tab_id||busy} aria-pressed={Boolean(t.tab_id&&selected===t.tab_id)} onClick={()=>choose(t)}><strong>{t.label}</strong><span>{t.tab_id?'Ocupada':'Livre'}</span>{t.tab_id&&<><small>{t.orders_count} pedidos</small><strong>{money(t.unpaid_total)}</strong></>}</button>)}</div>
 {!all.length&&<p>Nenhuma mesa cadastrada ou comanda avulsa aberta.</p>}
 </>}
 {detail&&detail.id===selected&&<section className="panel" aria-label="Detalhes da comanda"><div className="line"><h4>{detail.label}</h4><button type="button" className="secondary" onClick={()=>setSelected(null)} disabled={busy}>Fechar detalhes</button></div>
 <p>Aberta em {date(detail.opened_at)} · {detail.orders_count} pedidos</p>
 <p>Valor dos pedidos não cancelados: <strong>{money(detail.base_total)}</strong></p><p>Valor sem recebimento registrado: <strong>{money(detail.unpaid_total)}</strong></p>
 {Number(detail.recorded_payments)>0&&<p role="status">Existem recebimentos registrados. Confira antes de liquidar a conta.</p>}
 {detail.orders.map(o=><div className="panel" key={o.id}><div className="line"><strong>#{o.id.slice(0,8)}</strong><span>{money(o.total)}</span></div><small>{date(o.created_at)} · {o.status==='cancelled'?'Cancelado':o.preparation_status||o.status} · {o.paid?'Recebido':'Sem recebimento'}</small>{Array.isArray(o.items)&&o.items.map((item,i)=><p key={i}>{item.quantity} × {item.name}{Array.isArray(item.modifiers)&&item.modifiers.map((m,j)=><small key={j} style={{display:'block',paddingLeft:12}}>{typeof m==='string'?m:m?.name||''}</small>)}</p>)}{o.notes&&<small>{o.notes}</small>}</div>)}
 {Number(detail.orders_count)>25&&<div className="line"><button type="button" className="secondary" disabled={offset===0||busy} onClick={()=>setOffset(n=>Math.max(0,n-25))}>Anterior</button><button type="button" className="secondary" disabled={offset+25>=Number(detail.orders_count)||busy} onClick={()=>setOffset(n=>n+25)}>Próxima</button></div>}
 {Number(detail.orders_count)===0&&detail.status==='open'&&<button type="button" disabled={busy} onClick={()=>void cancelEmpty()}>Cancelar comanda vazia</button>}
 <p><small>O fechamento financeiro está em homologação e ainda não foi liberado. Os valores exibidos são os lançamentos existentes, sem ajuste de pagamento.</small></p></section>}
 </section>
}
