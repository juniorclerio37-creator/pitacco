import React,{useEffect,useState} from 'react';
import IfoodShippingOrder from './IfoodShippingOrder.jsx';
import IfoodExternalShippingTest from './IfoodExternalShippingTest.jsx';
const currency=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const time=v=>Number.isFinite(v)?Math.ceil(v/60)+' min':'—';
const errors={DeliveryDistanceTooHigh:'A distância excede a cobertura do iFood.',ServiceAreaMismatch:'Endereço fora da cobertura.',HighDemand:'Alta demanda de entregadores.',OffOpeningHours:'Fora do horário de funcionamento da logística.',MerchantEasyDeliveryDisabled:'Serviço sob demanda ainda não habilitado para a loja.',UnavailableFleet:'Não há entregadores disponíveis.',OriginNotFound:'Origem da loja não localizada pelo iFood.'};
export default function IfoodShippingTest({client,store}){
 const [status,setStatus]=useState(null),[order,setOrder]=useState(''),[result,setResult]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const [lat,setLat]=useState(''),[lng,setLng]=useState(''),[scenario,setScenario]=useState(1),[checkedAt,setCheckedAt]=useState(null);
 const [expected,setExpected]=useState(''),[authCheck,setAuthCheck]=useState(null),[evidence,setEvidence]=useState(null),[diagError,setDiagError]=useState(''),[diagBusy,setDiagBusy]=useState(false);
 const [session,setSession]=useState(null),[sessionSnapshot,setSessionSnapshot]=useState(null),[sessionBusy,setSessionBusy]=useState(false),[sessionError,setSessionError]=useState('');
 const sessionPolls=session?((sessionSnapshot?.polls||[]).filter(p=>p.client_id===session.clientId&&p.request_started_at&&Date.parse(p.request_started_at)>=Date.parse(session.startedAt)&&(!session.endedAt||Date.parse(p.checked_at)<=Date.parse(session.endedAt)))):[];
 const intervals=sessionPolls.slice().sort((a,b)=>Date.parse(a.request_started_at)-Date.parse(b.request_started_at)).map((p,i,all)=>i?(Date.parse(p.request_started_at)-Date.parse(all[i-1].request_started_at))/1000:null).filter(x=>x!==null);
 const stamp=v=>v?new Date(v).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'}):'—';
 const scenarios=[['Polling de eventos','Intervalo, acknowledgment e duplicidade'],['Pedido do iFood','Cotação, entregador e código de coleta'],['Pedido externo','Cotação, criação e código de coleta'],['Alteração de endereço','Aceitar ou recusar pelo rastreamento'],['Cancelamento','Criar pedido e selecionar motivo oficial']];
 async function call(action,extra={}){const r=await client.functions.invoke('ifood-shipping',{body:{action,store_id:store,...extra}});if(r.error){const d=await r.error.context?.clone?.().json().catch(()=>null);throw Error(d?.error||'Shipping indisponível.');}return r.data;}
 async function run(action,extra){setBusy(true);setError('');setResult(null);try{const d=await call(action,extra);if(action==='status'){setStatus(d);setCheckedAt(new Date());setOrder(old=>d.orders?.some(o=>o.id===old)?old:d.orders?.length===1?d.orders[0].id:'')}else setResult(d)}catch(e){setError(e.message)}finally{setBusy(false)}}
 async function diagnose(action){
  setDiagBusy(true);setDiagError('');
  if(action==='test_auth')setAuthCheck(null);
  else setEvidence(null);
  try{const d=await call(action,action==='test_auth'?{expected_client_id:expected.trim()}:{});if(action==='test_auth')setAuthCheck(d);else setEvidence(d)}
  catch(e){setDiagError(e.message)}finally{setDiagBusy(false)}
 }
 async function startSession(){
  if(sessionBusy||!authCheck?.authenticated||authCheck.client_id!==expected.trim()||authCheck.client_id!==status?.client_id)return;
  setSessionBusy(true);setSessionError('');
  try{const d=await call('poll_evidence');if(d.client_id!==authCheck.client_id||!Number.isFinite(Date.parse(d.checked_at)))throw Error('Identidade da sessão não confirmada.');
   setSessionSnapshot(d);setSession({clientId:d.client_id,startedAt:d.checked_at,endedAt:null});
  }catch(e){setSessionError(e.message)}finally{setSessionBusy(false)}
 }
 async function endSession(){
  if(sessionBusy||!session||session.endedAt)return;
  setSessionBusy(true);setSessionError('');
  try{const d=await call('poll_evidence');if(d.client_id!==session.clientId||!Number.isFinite(Date.parse(d.checked_at)))throw Error('Identidade da sessão não confirmada.');
   setSessionSnapshot(d);setSession(old=>({...old,endedAt:d.checked_at}));
  }catch(e){setSessionError(e.message)}finally{setSessionBusy(false)}
 }
 useEffect(()=>{
  if(!session||session.endedAt||sessionBusy||scenario!==1)return;
  let cancelled=false,running=false;
  async function refresh(){
   if(running)return;running=true;
   try{const d=await call('poll_evidence');if(!cancelled){if(d.client_id!==session.clientId)throw Error('Client ID mudou durante a sessão.');setSessionSnapshot(d);setSessionError('');}}
   catch(e){if(!cancelled)setSessionError(e.message)}finally{running=false;}
  }
  const timer=setInterval(refresh,10000);
  return()=>{cancelled=true;clearInterval(timer)};
 },[session,sessionBusy,scenario,store,client]);
 useEffect(()=>{setStatus(null);setOrder('');run('status')},[store,client]);
 return <section className="ih-shipping" aria-label="Homologação Shipping iFood">
  <header className="ih-shipping-intro"><small>AMBIENTE DE TESTE · SHIPPING</small><h3>Roteiro oficial de homologação</h3><p>Execute e grave cada cenário separadamente. Nenhuma aprovação é presumida; confira as respostas reais e os logs oficiais.</p></header>
  <div className="ih-shipping-account"><div><strong>{status?'Contexto de teste encontrado':'Contexto de teste não confirmado'}</strong><p>Aplicativo de teste: <code>{status?.client_id||'—'}</code></p>{status?.credential_source&&<p>Origem da credencial ativa: {status.credential_source==='vault'?'Cofre protegido · revisão '+status.credential_revision:'Configuração do servidor'}</p>}<p>Merchant ID: <code>{status?.merchant_id||'—'}</code></p>{checkedAt&&<p>Consulta local: {checkedAt.toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})} (Brasília)</p>}<small>A consulta do contexto não confirma autenticação na API iFood.</small></div><button type="button" className="secondary" disabled={busy} onClick={()=>run('status')}>{busy?'Consultando…':'Atualizar contexto e pedidos'}</button></div>
  <nav className="ih-shipping-scenarios" aria-label="Cenários oficiais Shipping">{scenarios.map(([title,description],i)=><button type="button" key={title} disabled={busy} aria-current={scenario===i+1?'step':undefined} onClick={()=>{setScenario(i+1);setError('')}}><span>{i+1}</span><div><strong>{title}</strong><small>{description}</small></div></button>)}</nav>
  <div className="ih-shipping-stage"><small>CENÁRIO {scenario} DE 5</small><h4>{scenarios[scenario-1][0]}</h4>
  {scenario===1&&<>
  <p>O servidor utiliza o agendamento existente de 30 segundos. As consultas abaixo não disparam polling adicional.</p>
  <label>Client ID de teste do Developer Portal<input value={expected} onChange={e=>{setExpected(e.target.value);setAuthCheck(null)}} autoComplete="off" placeholder="Cole apenas o Client ID"/></label>
  {expected.trim()&&status?.client_id&&expected.trim()!==status.client_id&&<p role="alert">O Client ID configurado difere do aplicativo informado. Não altere credenciais de produção.</p>}
  <button type="button" disabled={busy||diagBusy||!status?.client_id||expected.trim()!==status.client_id} onClick={()=>diagnose('test_auth')}>Testar autenticação</button>
  {authCheck&&<p role="status">{authCheck.authenticated?'OAuth confirmado':'OAuth não confirmado'} · {stamp(authCheck.checked_at)}{authCheck.provider_http?' · HTTP '+authCheck.provider_http:''}. Não comprova permissão Shipping.</p>}
  <section aria-label="Sessão de evidências Shipping">
   <h5>Sessão de evidências</h5><p>Inicie antes de gravar. A tela atualiza os registros a cada 10 segundos, sem enviar polling adicional ao iFood. Encerrar a sessão não interrompe o agendador compartilhado nem o recebimento de pedidos.</p>
   <button type="button" disabled={sessionBusy||diagBusy||!authCheck?.authenticated||authCheck.client_id!==expected.trim()||!!(session&&!session.endedAt)} onClick={startSession}>Iniciar coleta de evidências</button>
   <button type="button" className="secondary" disabled={sessionBusy||!session||!!session.endedAt} onClick={endSession}>Encerrar coleta de evidências</button>
   {sessionError&&<p role="alert">{sessionError}</p>}
   {session&&<div role="status"><p>{session.endedAt?'Coleta encerrada':'Coleta em andamento'} · Início: {stamp(session.startedAt)} · Fim: {stamp(session.endedAt)} · Client ID: {session.clientId}</p>
   <p>Consultas desta sessão na amostra: {sessionPolls.length} · ACKs: {sessionPolls.reduce((n,p)=>n+p.acknowledged,0)} · Duplicidades confirmadas: {sessionPolls.flatMap(p=>p.event_attempts||[]).filter(a=>a.duplicate===true).length}</p>
   <p>Intervalos observados: {intervals.length?intervals.map(n=>n.toFixed(1)+' s').join(' · '):'Aguardando registros suficientes'}</p>
   <p>Última leitura: {stamp(sessionSnapshot?.checked_at)}. Histórico limitado aos 30 registros mais recentes; exporte os logs oficiais.</p></div>}
  </section>
  <button type="button" className="secondary" disabled={busy||diagBusy||!status} onClick={()=>diagnose('poll_evidence')}>{diagBusy?'Consultando…':'Atualizar registros do polling'}</button>
  {diagError&&<p role="alert">{diagError}</p>}
  {evidence&&<section aria-label="Registros reais do polling">
   <h5>Agendador existente</h5>
   {evidence.scheduler?.available?(evidence.scheduler.jobs.length?evidence.scheduler.jobs.map((j,i)=><p key={i}>{j.active?'Ativo':'Inativo'} · Intervalo: {j.schedule} · Destino: {j.target==='pitacco_internal_gateway'?'Gateway interno da VPS':j.target==='pitacco_api'?'API Pitacco':j.target==='legacy_cloud'?'Supabase Cloud antigo — conferir VPS':'Outro destino — verificar'}</p>):<p>Agendador não localizado.</p>):<p>Diagnóstico do agendador indisponível.</p>}
   <p>Consulta: {stamp(evidence.checked_at)} · Último sucesso: {stamp(evidence.last_poll_ok)}</p>
   <p>Próxima elegibilidade: {stamp(evidence.poll_after)} · Reserva ativa: {evidence.lease_active?'sim':'não'}</p>
   <p>Últimas 24 horas, até 30 registros por lista. Registros anteriores à atualização podem não possuir Client ID ou início da requisição. Confirme também no Developer Portal.</p>
   <h5>Requisições registradas: {evidence.polls.length}</h5>
   <p>Eventos recebidos: {evidence.polls.reduce((n,p)=>n+p.events,0)} · Acknowledgments: {evidence.polls.reduce((n,p)=>n+p.acknowledged,0)} (amostra exibida)</p>
   {evidence.polls.length===0?<p>Nenhuma execução registrada nesse período. Verifique o agendador na VPS.</p>:<div style={{overflowX:'auto'}}><table><thead><tr><th>Início (Brasília)</th><th>Fim (Brasília)</th><th>Client ID</th><th>HTTP</th><th>Eventos</th><th>ACK</th><th>Resultado</th></tr></thead><tbody>{evidence.polls.map(p=><tr key={p.id}><td>{stamp(p.request_started_at)}</td><td>{stamp(p.checked_at)}</td><td>{p.client_id||'Não registrado'}</td><td>{p.http||'Sem resposta'}</td><td>{p.events}</td><td>{p.acknowledged}</td><td>{p.ok?'OK':'Falha'}</td></tr>)}</tbody></table></div>}
   <h5>Tentativas de processamento e ACK</h5>
   <p>Duplicidades confirmadas pelo processamento: {evidence.polls.flatMap(p=>p.event_attempts||[]).filter(a=>a.duplicate===true).length} (amostra exibida; até 100 tentativas por consulta)</p>
   {evidence.polls.flatMap(p=>(p.event_attempts||[]).map((a,i)=>({...a,key:p.id+'-'+i,client:p.client_id}))).map(a=><div key={a.key}><code>{a.event_id}</code><p>{a.duplicate?'Duplicidade identificada':'Sem confirmação de duplicidade'} · Processado: {stamp(a.processed_at)} · ACK: {a.ack_http??'Não registrado'} · {stamp(a.ack_at)} · Aplicativo: {a.client||'Não registrado'}</p></div>)}
   <h5>Eventos únicos persistidos</h5>
   {evidence.events.length===0?<p>Nenhum evento Shipping registrado nesse período.</p>:<ul>{evidence.events.map(e=><li key={e.id}><code>{e.id}</code> · {e.code} · {stamp(e.received_at)}</li>)}</ul>}
   <p>Apenas duplicidades confirmadas pelo processamento são contabilizadas. A ausência de duplicados registrados não comprova o descarte; valide um evento real repetido e confira os logs oficiais.</p>
  </section>}
  <ol><li>Mostre chamadas consecutivas de /polling com intervalo de 30 segundos.</li><li>Gere um evento de teste e confirme o /acknowledgment imediatamente após o processamento.</li><li>Comprove a deduplicação pelo eventId nos registros de processamento. Não simule evidência.</li></ol>
  <a className="ih-doclink" href="https://developer.ifood.com.br/pt-BR/" target="_blank" rel="noopener noreferrer">Abrir Developer Portal · Logs da API</a></>}

  {status&&scenario===2&&<>
  <h5>Pedido recebido do iFood</h5><label>Pedido de teste elegível<select value={order} disabled={busy} onChange={e=>{setOrder(e.target.value);setResult(null)}}><option value="">Selecione</option>{(status.orders||[]).map(o=><option key={o.id} value={o.id}>#{o.number}</option>)}</select></label>
  {!status.orders?.length&&<p>Gere um pedido de teste de entrega própria no Portal do Desenvolvedor iFood.</p>}
  {order&&<IfoodShippingOrder key={order} client={client} store={store} order={order}/>}</>}
  {status&&[3,5].includes(scenario)&&<><h5>Pedido externo — cotação de homologação</h5><p>Utilize coordenadas de um endereço sintético dentro da cobertura do iFood.</p>
  <form onSubmit={e=>{e.preventDefault();run('outside_quote',{latitude:Number(lat),longitude:Number(lng)})}}>
   <label>Latitude do endereço de teste<input type="number" min="-90" max="90" step="any" value={lat} required onChange={e=>setLat(e.target.value)}/></label>
   <label>Longitude do endereço de teste<input type="number" min="-180" max="180" step="any" value={lng} required onChange={e=>setLng(e.target.value)}/></label>
   <button disabled={busy}>Consultar cotação de entrega</button>
  </form></>}
  {busy&&<p role="status">Consultando…</p>}{error&&<p role="alert">{error}</p>}
  {[3,5].includes(scenario)&&result?.available===false&&<p role="alert">{errors[result.provider_code]||'O iFood não disponibilizou uma cotação.'} HTTP {result.provider_http}{result.provider_code?' · '+result.provider_code:''}</p>}
  {[3,5].includes(scenario)&&result?.quote&&<div role="status"><h5>Cotação oficial</h5><p>Valor do parceiro: <strong>{currency.format(result.quote.netValue)}</strong></p><p>Previsão: {time(result.quote.deliveryTime?.min)} – {time(result.quote.deliveryTime?.max)}</p><p>Validade: {new Date(result.quote.expirationAt).toLocaleString('pt-BR')}</p><small>Referência {result.quote.id}</small></div>}
  {scenario===4&&<p>Use um pedido externo de homologação já criado no cenário 3. Abra o rastreamento oficial, solicite novo endereço e retorne para decidir. Demonstre as duas decisões com solicitações distintas.</p>}
  {scenario===5&&<p>Crie um pedido externo de teste antes da coleta; consulte e selecione o motivo oficial de cancelamento.</p>}
  {status?.external_create_enabled&&[3,4,5].includes(scenario)&&<IfoodExternalShippingTest key={store} client={client} store={store} scenario={scenario} quote={result?.quote||null} latitude={Number(lat)} longitude={Number(lng)}/>}
  {!status&&scenario!==1&&<p role="status">Atualize o contexto da loja de teste antes de executar este cenário.</p>}
  </div><div className="ih-shipping-foot"><strong>Entrega das evidências</strong><p>Grave um vídeo por cenário, informe data, hora e client_id. Exporte HTTP Requests pelo Developer Portal e anexe os logs no chamado. Não grave tokens ou client secrets.</p></div>
 </section>;
}
