import React,{useEffect,useState} from 'react';
import IfoodShippingOrder from './IfoodShippingOrder.jsx';
import IfoodExternalShippingTest from './IfoodExternalShippingTest.jsx';
const currency=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const time=v=>Number.isFinite(v)?Math.ceil(v/60)+' min':'—';
const errors={DeliveryDistanceTooHigh:'A distância excede a cobertura do iFood.',ServiceAreaMismatch:'Endereço fora da cobertura.',HighDemand:'Alta demanda de entregadores.',OffOpeningHours:'Fora do horário de funcionamento da logística.',MerchantEasyDeliveryDisabled:'Serviço sob demanda ainda não habilitado para a loja.',UnavailableFleet:'Não há entregadores disponíveis.',OriginNotFound:'Origem da loja não localizada pelo iFood.'};
export default function IfoodShippingTest({client,store}){
 const [status,setStatus]=useState(null),[order,setOrder]=useState(''),[result,setResult]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const [lat,setLat]=useState(''),[lng,setLng]=useState(''),[scenario,setScenario]=useState(1),[checkedAt,setCheckedAt]=useState(null);
 const scenarios=[['Polling de eventos','Intervalo, acknowledgment e duplicidade'],['Pedido do iFood','Cotação, entregador e código de coleta'],['Pedido externo','Cotação, criação e código de coleta'],['Alteração de endereço','Aceitar ou recusar pelo rastreamento'],['Cancelamento','Criar pedido e selecionar motivo oficial']];
 async function call(action,extra={}){const r=await client.functions.invoke('ifood-shipping',{body:{action,store_id:store,...extra}});if(r.error){const d=await r.error.context?.clone?.().json().catch(()=>null);throw Error(d?.error||'Shipping indisponível.');}return r.data;}
 async function run(action,extra){setBusy(true);setError('');setResult(null);try{const d=await call(action,extra);if(action==='status'){setStatus(d);setCheckedAt(new Date());setOrder(old=>d.orders?.some(o=>o.id===old)?old:d.orders?.length===1?d.orders[0].id:'')}else setResult(d)}catch(e){setError(e.message)}finally{setBusy(false)}}
 useEffect(()=>{setStatus(null);setOrder('');run('status')},[store,client]);
 return <section className="ih-shipping" aria-label="Homologação Shipping iFood">
  <header className="ih-shipping-intro"><small>AMBIENTE DE TESTE · SHIPPING</small><h3>Roteiro oficial de homologação</h3><p>Execute e grave cada cenário separadamente. Nenhuma aprovação é presumida; confira as respostas reais e os logs oficiais.</p></header>
  <div className="ih-shipping-account"><div><strong>{status?'Contexto de teste encontrado':'Contexto de teste não confirmado'}</strong><p>Aplicativo de teste: <code>{status?.client_id||'—'}</code></p><p>Merchant ID: <code>{status?.merchant_id||'—'}</code></p>{checkedAt&&<p>Consulta local: {checkedAt.toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})} (Brasília)</p>}<small>A consulta do contexto não confirma autenticação na API iFood.</small></div><button type="button" className="secondary" disabled={busy} onClick={()=>run('status')}>{busy?'Consultando…':'Atualizar contexto e pedidos'}</button></div>
  <nav className="ih-shipping-scenarios" aria-label="Cenários oficiais Shipping">{scenarios.map(([title,description],i)=><button type="button" key={title} disabled={busy} aria-current={scenario===i+1?'step':undefined} onClick={()=>{setScenario(i+1);setError('')}}><span>{i+1}</span><div><strong>{title}</strong><small>{description}</small></div></button>)}</nav>
  <div className="ih-shipping-stage"><small>CENÁRIO {scenario} DE 5</small><h4>{scenarios[scenario-1][0]}</h4>
  {scenario===1&&<><p>Confira no Developer Portal as requisições do mesmo aplicativo de teste indicado acima. A verificação não dispara polling adicional.</p><ol><li>Mostre chamadas consecutivas de /polling com intervalo de 30 segundos.</li><li>Gere um evento de teste e confirme o /acknowledgment imediatamente após o processamento.</li><li>Comprove a deduplicação pelo eventId nos registros de processamento. Não simule evidência.</li></ol><p>Os registros internos de deduplicação ainda não são exibidos nesta tela; valide-os separadamente antes de gravar.</p><a className="ih-doclink" href="https://developer.ifood.com.br/pt-BR/" target="_blank" rel="noopener noreferrer">Abrir Developer Portal · Logs da API</a></>}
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
