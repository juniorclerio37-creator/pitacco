import React,{useEffect,useState} from 'react';
const labels=['Principal','Secundária 1','Secundária 2'];
const yes=v=>v===true?'Sim':v===false?'Não':'—';
export default function ControlMarketplaceDiagnostics({client,stores,provider}){
 const [store,setStore]=useState(''),[data,setData]=useState(null),[status,setStatus]=useState('idle'),[refresh,setRefresh]=useState(0);
 useEffect(()=>{let active=true;setData(null);if(!store){setStatus('idle');return}
 setStatus('loading');Promise.resolve(client.rpc('pitacco_owner_marketplace_diagnostics_v2',{p_store:store,p_provider:provider})).then(r=>{
  if(!active)return;if(r.error||!r.data||!Array.isArray(r.data.accounts)){setStatus('error');return}
  setData(r.data);setStatus('ready');
 }).catch(()=>{if(active)setStatus('error')});return()=>{active=false}},[client,store,provider,refresh]);
 return <section className="ih-webhook"><h4>Diagnóstico Multilojas</h4>
 <label>Estabelecimento<select value={store} onChange={e=>setStore(e.target.value)}><option value="">Selecione</option>{stores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
 {store&&<button className="secondary" type="button" onClick={()=>setRefresh(n=>n+1)}>Consultar vínculos</button>}
 {status==='loading'&&<p role="status">Consultando…</p>}
 {status==='error'&&<p role="status">Diagnóstico indisponível. Nenhum vínculo foi alterado.</p>}
 {data&&<><p>{data.accounts.length}/3 vagas · Cadastro: {yes(data.configured)} · Recebimento habilitado no banco: {yes(data.rollout_enabled)}</p>
 <div style={{overflowX:'auto'}}><table><thead><tr><th>Conta</th><th>Vínculo</th><th>Autorização registrada</th><th>Pedidos</th>{provider==='99food'&&<><th>Admissão</th><th>Ações</th><th>Logística</th><th>Pendências</th></>}</tr></thead>
 <tbody>{data.accounts.map(r=><tr key={r.connection_id}><td>{labels[r.slot-1]} · {r.name||'Sem nome'}<br/><small>{r.external_shop_id}</small></td><td>{({authorized:'Autorizada',paused:'Pausada',pending:'Pendente'})[r.state]||r.state}</td><td>{yes(r.authorization_registered)}</td><td>{r.orders_count}</td>{provider==='99food'&&<><td>{yes(r.admission_enabled)}</td><td>{yes(r.actions_enabled)}</td><td>{yes(r.own_logistics_enabled)}</td><td>{r.pending_actions}</td></>}</tr>)}</tbody></table></div>
 <p>Consulta dos registros do banco. Não confirma token válido, serviço VPS ativo ou homologação oficial.</p></>}
 </section>
}
