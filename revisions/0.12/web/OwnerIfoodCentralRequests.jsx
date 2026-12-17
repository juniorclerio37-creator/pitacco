import React,{useEffect,useRef,useState} from 'react';
import './marketplace-connections.css';
const labels={pending:'Em análise',awaiting:'Aguardando lojista',active:'Conectada',rejected:'Recusada'};
export default function OwnerIfoodCentralRequests({client}){
 const [rows,setRows]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const running=useRef(false);
 const [filter,setFilter]=useState('all');
 async function load(){const r=await client.rpc('pitacco_owner_ifood_central_requests');if(r.error)throw r.error;setRows(r.data||[])}
 useEffect(()=>{const refresh=()=>{if(!running.current)load().catch(e=>setError(e.message))};refresh();const timer=setInterval(refresh,15000);return()=>clearInterval(timer)},[client]);
 async function run(fn){if(running.current)return;running.current=true;setBusy(true);setError('');setNotice('');try{await fn();await load()}catch(e){setError(e.message||'Não foi possível concluir a ação.')}finally{running.current=false;setBusy(false)}}
 function review(r,action){if(action==='awaiting'&&!window.confirm('Confira o Merchant ID e a titularidade. Você já solicitou a permissão no Portal do Desenvolvedor iFood?'))return;if(action==='rejected'&&!window.confirm('Recusar esta solicitação?'))return;run(async()=>{const v=await client.rpc('pitacco_owner_ifood_central_review',{p_request:r.id,p_action:action});if(v.error)throw v.error})}
 function approve(r){if(!window.confirm('Você conferiu a titularidade deste estabelecimento e a aprovação no Portal do Parceiro? A ativação ainda depende da resposta da API iFood.'))return;run(async()=>{const v=await client.functions.invoke('ifood-central-link',{body:{request_id:r.id}});if(v.error){const d=await v.error.context?.clone?.().json().catch(()=>null);throw Error(d?.error||'Falha na verificação da autorização iFood.')}if(v.data?.linked!==true)throw Error(v.data?.error||'Autorização não confirmada.');setNotice('Vínculo centralizado habilitado: '+(v.data.provider_name||r.store_name))})}
 return <section className="mc-shell" aria-label="Solicitações de integração iFood">
 <header className="mc-header"><span className="mc-brand mc-ifood">iFood</span><div><h4>Solicitações de integração</h4><p>Gerencie as permissões de cada estabelecimento.</p></div></header>
 <div className="mc-capacity"><strong>{rows?.filter(r=>r.state==='pending').length??'—'} em análise</strong><small>{rows?.filter(r=>r.state==='awaiting').length??'—'} aguardando autorização do lojista</small></div>
 <div className="mc-info"><strong>Prazo de análise: até 24 horas.</strong><p>Confira a titularidade, envie a permissão no Portal do Desenvolvedor e só então confirme o envio aqui. O Pitacco não envia essa permissão automaticamente.</p></div>
 <div className="mc-line"><label>Filtrar solicitações <select value={filter} onChange={e=>setFilter(e.target.value)}><option value="all">Todas</option>{Object.entries(labels).map(([key,label])=><option key={key} value={key}>{label}</option>)}</select></label><button type="button" className="secondary" disabled={busy} onClick={()=>run(async()=>{})}>Atualizar solicitações</button></div>
 {rows===null&&!error&&<p>Consultando…</p>}{rows?.filter(r=>filter==='all'||r.state===filter).length===0&&<p>Nenhuma solicitação neste filtro.</p>}
 {rows?.filter(r=>filter==='all'||r.state===filter).map(r=><article key={r.id} className="mc-account"><div className="mc-line"><strong>{r.store_name}</strong><span className="mc-status" data-state={r.state}>{labels[r.state]||r.state}</span></div><small>Merchant ID</small><code className="mc-id">{r.merchant_id}</code><button type="button" className="secondary" onClick={()=>navigator.clipboard.writeText(r.merchant_id).then(()=>setNotice('Merchant ID copiado.')).catch(()=>setError('Não foi possível copiar. Selecione o ID manualmente.'))}>Copiar Merchant ID</button>
 {r.provider_name&&<p>{r.provider_name}</p>}
 {r.state==='pending'&&<><a className="mc-link" href="https://developer.ifood.com.br/pt-BR/" target="_blank" rel="noopener noreferrer">1. Abrir Portal do Desenvolvedor ↗</a><button type="button" disabled={busy} onClick={()=>review(r,'awaiting')}>2. Confirmar envio e liberar autorização</button></>}
 {r.state==='awaiting'&&<><p>O lojista já pode acessar o Portal do Parceiro. A autorização é verificada automaticamente a cada minuto.</p><button type="button" disabled={busy} onClick={()=>approve(r)}>Verificar agora (opcional)</button></>}
 {['pending','awaiting'].includes(r.state)&&<button type="button" className="secondary" disabled={busy} onClick={()=>review(r,'rejected')}>Recusar solicitação</button>}
 </article>)}
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 </section>;
}
