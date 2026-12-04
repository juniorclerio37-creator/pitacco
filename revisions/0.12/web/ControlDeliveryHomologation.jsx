import React,{useEffect,useRef,useState} from 'react';
import {runDeliveryPreflight,preflightProviders,canPrepareSandboxReservation,prepareSandboxReservation,canSendSandboxReservation,sendSandboxReservation,canCancelSandboxScenario,cancelSandboxScenario,quote99Sandbox,canUse99Scenario,reserve99Scenario,send99Scenario,canCancel99Scenario,cancel99Scenario,previewPartnerSandboxQuote,enrollLalamoveSandboxQuote,quoteStore99Sandbox,canUseStore99Scenario,reserveStore99Scenario,sendStore99Scenario,canCancelStore99Scenario,cancelStore99Scenario,prepareDeliveryScenario} from './deliveryHomologationPreflight.mjs';
const labels={credentials:'Credenciais',authentication:'Autenticação',environment:'Ambiente de teste',webhook:'Eventos / webhook',quote:'Cotação',dispatch:'Solicitação',tracking:'Acompanhamento',cancel:'Cancelamento e conciliação',approval:'Aprovação comercial'};
const statuses={passed:'Confirmado nesta execução',pending:'Pendente',unavailable:'Não confirmado',observed:'Monitor consultado',manual:'Ferramenta existente',recorded:'Registrado no servidor'};
export default function ControlDeliveryHomologation({client,provider,onOpenIfood,storeId=null}){
 const [report,setReport]=useState(null),[busy,setBusy]=useState(false),[failed,setFailed]=useState(false);
 const [reservationNotice,setReservationNotice]=useState(''),[preview,setPreview]=useState(null);
 const [prepared,setPrepared]=useState(null);
 const generation=useRef(0),running=useRef(false);
 useEffect(()=>{generation.current++;running.current=false;setReport(null);setBusy(false);setFailed(false);setReservationNotice('');setPreview(null);setPrepared(null);return()=>{generation.current++;running.current=false}},[client,provider,storeId]);
 if(!preflightProviders.includes(provider))return null;
 async function run(){
  if(running.current)return;
  const ticket=++generation.current;running.current=true;setBusy(true);setFailed(false);setReport(null);
  try{
   const result=await runDeliveryPreflight(provider,{rpc:(...args)=>client.rpc(...args),invoke:(...args)=>client.functions.invoke(...args),storeId});
   if(ticket===generation.current)setReport({...result,checkedAt:new Date().toISOString()});
  }catch{if(ticket===generation.current)setFailed(true)}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function prepare(){
  if(running.current||!storeId)return;
  const ticket=++generation.current;running.current=true;setBusy(true);setPrepared(null);setFailed(false);
  try{const d=await prepareDeliveryScenario(provider,storeId,{invoke:(...a)=>client.functions.invoke(...a)});if(ticket===generation.current)setPrepared(d);}
  catch{if(ticket===generation.current)setFailed(true)}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function reserve(scenario){
  if(running.current||!canPrepareSandboxReservation(report,scenario,storeId))return;
  const price=(scenario.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  if(!window.confirm('Preparar a reserva da cotação de teste de '+price+' para este estabelecimento? Nenhuma solicitação será enviada ao parceiro nesta etapa.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   await prepareSandboxReservation(report,scenario,storeId,{rpc:(...args)=>client.rpc(...args),confirmed:true});
   if(ticket===generation.current){setReport(null);setReservationNotice('Reserva de teste registrada. Nenhum pedido foi enviado ao parceiro. Execute a verificação novamente para consultar o estado e preparar o envio.');}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Não foi possível confirmar a reserva. Consulte a situação antes de tentar novamente.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function send(scenario){
  if(running.current||!canSendSandboxReservation(report,scenario,storeId))return;
  const price=(scenario.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  if(!window.confirm('Executar a solicitação exclusivamente no ambiente de teste, pelo valor cotado de '+price+'? Se o resultado não for confirmado, consulte o histórico e não repita o envio.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   const result=await sendSandboxReservation(report,scenario,storeId,{invoke:(...args)=>client.functions.invoke(...args),confirmed:true});
   if(ticket===generation.current){setReport(null);setReservationNotice(result.state==='submitted'?'Solicitação de teste registrada. Consulte o histórico para validar o acompanhamento.':'Resultado incerto. Não repita a solicitação; consulte a conciliação.');}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Envio não confirmado ou executor indisponível. Consulte a situação antes de qualquer nova ação.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function cancel(s){
  if(running.current||!canCancelSandboxScenario(report,s,storeId))return;
  if(!window.confirm('Confirma que o pacote de teste ainda está na loja, que não houve coleta e que pode existir taxa de cancelamento? Esta ação cancela somente a solicitação logística de homologação.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   const r=await cancelSandboxScenario(report,s,storeId,{invoke:(...args)=>client.functions.invoke(...args),feeAck:true,storeHasPackage:true});
   if(ticket===generation.current){setReport(null);setReservationNotice(r.state==='cancellation_requested'?'Cancelamento solicitado. Aguarde confirmação do parceiro e conciliação.':r.state==='cancellation_rejected'?'Cancelamento recusado. Consulte o parceiro.':'Resultado incerto. Não repita a solicitação; consulte a conciliação.');}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Cancelamento não confirmado. Consulte a situação antes de qualquer nova ação.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function quote99(){
  if(running.current||provider!=='99entrega'||!window.confirm('Consultar uma cotação de moto usando exclusivamente o cenário sintético autorizado da conta de homologação? Nenhuma entrega será contratada.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   const r=await quote99Sandbox({invoke:(...args)=>client.functions.invoke(...args),confirmed:true});
   if(ticket===generation.current){setReport(null);setReservationNotice('Cotação de teste registrada: '+(r.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})+'. Atualize a verificação para consultar o histórico.');}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Cotação não confirmada. Verifique a conta de homologação, o cenário autorizado e a configuração do executor.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function quoteStore99(){
  if(running.current||provider!=='99entrega'||!storeId||!window.confirm('Registrar cotação sintética usando exclusivamente a credencial da loja selecionada? Nenhuma entrega será contratada.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{const d=await quoteStore99Sandbox(storeId,{invoke:(...a)=>client.functions.invoke(...a),confirmed:true});if(ticket===generation.current){setReport(null);setReservationNotice('Cotação individual registrada: '+(d.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})+'. Atualize o histórico para preparar a reserva individual.');}}
  catch{if(ticket===generation.current)setReservationNotice('Cotação individual não confirmada. Confira a credencial, vínculo da conta e cenário autorizado.');}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function actStore99(s,send){
  if(running.current||!canUseStore99Scenario(report,s,storeId,send?'reserved':'not_reserved'))return;
  const price=(s.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  if(!window.confirm((send?'Executar solicitação':'Preparar reserva')+' de teste da loja selecionada por '+price+'? Somente homologação.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{const d=send?await sendStore99Scenario(report,s,storeId,{invoke:(...a)=>client.functions.invoke(...a),confirmed:true}):await reserveStore99Scenario(report,s,storeId,{rpc:(...a)=>client.rpc(...a),confirmed:true});
   if(ticket===generation.current){setReport(null);setReservationNotice(d.state==='reserved'?'Reserva individual registrada. Nenhum envio.':d.state==='submitted'?'Solicitação individual registrada.':'Resultado incerto. Não repita; consulte o histórico.');}}
  catch{if(ticket===generation.current){setReport(null);setReservationNotice('Operação não confirmada. Consulte o histórico antes de repetir.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function act99(s,send){
  if(running.current||!canUse99Scenario(report,s,send?'reserved':'not_reserved'))return;
  const price=(s.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  if(!window.confirm((send?'Enviar solicitação de teste 99Entrega':'Preparar reserva de teste 99Entrega')+' pelo valor de '+price+'? Somente ambiente de homologação.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   const d=send?await send99Scenario(report,s,{invoke:(...a)=>client.functions.invoke(...a),confirmed:true}):await reserve99Scenario(report,s,{rpc:(...a)=>client.rpc(...a),confirmed:true});
   if(ticket===generation.current){setReport(null);setReservationNotice(d.state==='reserved'?'Reserva registrada, sem envio ao parceiro.':d.state==='submitted'?'Solicitação de teste registrada.':'Resultado incerto. Não repita o envio. Consulte o histórico.');}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Operação não confirmada. Consulte o histórico antes de qualquer nova ação.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function cancel99(s,reconcile){
  const individual=!!s.store_id;
  if(running.current||!(individual?canCancelStore99Scenario(report,s,storeId,reconcile):canCancel99Scenario(report,s,reconcile)))return;
  if(!reconcile&&!window.confirm('Confirma que o pacote de teste está na loja, não foi coletado e que pode existir taxa de cancelamento?'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setReservationNotice('');setFailed(false);
  try{
   const options={invoke:(...a)=>client.functions.invoke(...a),reconcile,feeAck:!reconcile,storeHasPackage:!reconcile};
   const d=individual?await cancelStore99Scenario(report,s,storeId,options):await cancel99Scenario(report,s,options);
   const notices={cancellation_requested:'Cancelamento solicitado. Consulte a confirmação.',cancellation_rejected:'Cancelamento recusado. Consulte o parceiro.',uncertain:'Resultado incerto. Não repita o envio; consulte a confirmação.',checking:'Cancelamento ainda não confirmado pelo parceiro.',unavailable:'Consulta indisponível.',cancellation_observed:'Cancelamento observado pelo parceiro. Conciliação de custos ainda pendente.'};
   if(ticket===generation.current){setReport(null);setReservationNotice(notices[d.state]);}
  }catch{if(ticket===generation.current){setReport(null);setReservationNotice('Operação não confirmada. Consulte o histórico antes de qualquer nova ação.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function quotePartner(){
  if(running.current||!storeId||!window.confirm('Consultar cotação usando somente os endereços sintéticos autorizados para esta conta de teste? Esta consulta não permite reservar ou contratar uma entrega.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setPreview(null);setReservationNotice('');setFailed(false);
  try{const d=await previewPartnerSandboxQuote(provider,storeId,{invoke:(...a)=>client.functions.invoke(...a),confirmed:true});if(ticket===generation.current)setPreview(d);}
  catch{if(ticket===generation.current)setReservationNotice('Cotação indisponível. Confira a conta de teste, os serviços e o cenário autorizado.');}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 async function enrollLala(vehicle){
  if(running.current||provider!=='lalamove'||!storeId||!window.confirm('Registrar cotação de '+(vehicle==='bike'?'bicicleta':'moto')+' para o pedido sintético autorizado? Nenhuma entrega será solicitada.'))return;
  const ticket=++generation.current;running.current=true;setBusy(true);setPreview(null);setReservationNotice('');setFailed(false);
  try{const d=await enrollLalamoveSandboxQuote(storeId,vehicle,{invoke:(...a)=>client.functions.invoke(...a),confirmed:true});if(ticket===generation.current){setReport(null);setReservationNotice('Cenário registrado por '+(d.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})+'. Atualize a verificação para preparar a reserva. Nenhuma entrega enviada.');}}
  catch{if(ticket===generation.current){setReport(null);setReservationNotice('Registro não confirmado. Consulte o histórico e a configuração do cenário autorizado antes de repetir.');}}
  finally{if(ticket===generation.current){running.current=false;setBusy(false)}}
 }
 return <section className="ih-webhook" aria-label="Verificação de homologação logística"><h4>Verificação de homologação</h4><p>Confere o cofre e as APIs de diagnóstico existentes. Esta etapa não cria entregas, não autoriza custos e não substitui os cenários oficiais de homologação.</p>
 <div className="ih-detail-actions"><button type="button" disabled={busy} onClick={()=>void run()}>{busy?'Verificando…':'Executar verificação automática'}</button><button type="button" disabled={busy||!storeId} onClick={()=>void prepare()}>Preparar cenário autorizado</button>{['lalamove','uber-direct'].includes(provider)&&<button type="button" disabled={busy||!storeId} onClick={()=>void quotePartner()}>Consultar cotação de teste</button>}{provider==='lalamove'&&<><button type="button" disabled={busy||!storeId} onClick={()=>void enrollLala('moto')}>Registrar cenário · Moto</button><button type="button" disabled={busy||!storeId} onClick={()=>void enrollLala('bike')}>Registrar cenário · Bicicleta</button></>}{provider==='99entrega'&&<button type="button" disabled={busy} onClick={()=>void quote99()}>Gerar cotação global · Moto</button>}{provider==='99entrega'&&<button type="button" disabled={busy||!storeId} onClick={()=>void quoteStore99()}>Gerar cotação da loja · Moto</button>}{provider==='ifood-shipping'&&<button type="button" className="secondary" onClick={onOpenIfood}>Abrir homologação Shipping</button>}</div>
 {failed&&<p role="alert">Não foi possível concluir a verificação.</p>}{reservationNotice&&<p role="status">{reservationNotice}</p>}
 {prepared&&<div role="status"><h5>{prepared.state==='prepared'?'Cenário preparado':'Preparação pendente'}</h5><p>{{account_unverified:'Conta ou credencial vigente ainda não confirmada.',fixture_unavailable:'Falta cenário sintético aprovado e vigente, ou há duplicidade.',fixture_invalid:'Dados sintéticos inválidos.',executor_disabled:'Executor de homologação desativado.',comparison_only:'Cotação Uber somente comparativa; distância ainda não comprovada.',service_unverified:'Modal e cidade ainda não verificados.',synthetic_order_required:'Falta pedido isolado autorizado e contatos de teste.',synthetic_order_changed:'Pedido sintético indisponível, alterado ou não isolado.',quote_ready:'Cenário apto para solicitar cotação de teste; nenhuma contratação realizada.',ifood_order_ready:'Um pedido elegível de teste; abra a ferramenta Shipping.',ifood_select_order:'Há mais de um pedido de teste; selecione na ferramenta Shipping.',ifood_order_required:'Gere um pedido de teste de entrega própria no portal iFood.'}[prepared.reason]||'Preparação não confirmada.'}</p>{prepared.vehicles.length>0&&<p>Modais: {prepared.vehicles.map(v=>v==='bike'?'Bicicleta':'Moto').join(' · ')}</p>}</div>}
 {preview&&<div role="status"><h5>Cotação comparativa · não contratável</h5><p>Consulta de teste, revisão {preview.credential_revision}. Não registrada como cenário de contratação.</p>{preview.quotes.length===0?<p>Nenhuma cotação elegível.</p>:<ul>{preview.quotes.map((q,i)=><li key={i}>{q.vehicle==='bike'?'Bicicleta':q.vehicle==='moto'?'Moto':'Modal não confirmado'} · {(q.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})} · {q.distance_meters===null?'Distância não informada':(q.distance_meters/1000).toLocaleString('pt-BR')+' km'}{q.duration_minutes!==null?' · '+q.duration_minutes+' min':''} · Válida até {new Date(q.expires_at).toLocaleString('pt-BR')}</li>)}</ul>}</div>}
 {report&&<div role="status"><p>Consulta em {new Date(report.checkedAt).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}. Resultado desta sessão, não certificado de homologação.</p><ol>{report.steps.map(s=><li key={s.key}><strong>{labels[s.key]} · {statuses[s.status]}</strong><p>{s.detail}</p></li>)}</ol>{report.merchant&&<div><h5>Conta de teste do estabelecimento selecionado</h5><p>Credencial: {report.merchant.configured===true?'cadastrada · revisão '+report.merchant.revision:report.merchant.configured===false?'não cadastrada':'não confirmada'} · Receptor: {report.merchant.receiverPrepared===true?'preparado':report.merchant.receiverPrepared===false?'pendente':'não confirmado'} · Eventos assinados: {report.merchant.eventsVerified===true?'verificados':report.merchant.eventsVerified===false?'aguardando confirmação':'não confirmados'}.</p></div>}{<div><h5>Evidências anteriores · ambiente de teste</h5><p>Registros do mesmo cenário, consultados diretamente no histórico de entregas. Não correspondem necessariamente à credencial global testada acima.</p>{report.scenarios===null?<p>Histórico indisponível.</p>:report.scenarios.length===0?<p>Nenhum cenário de teste registrado.</p>:<ul>{report.scenarios.map(s=><li key={s.scenario_id}><strong>{s.quoted_at?'Cotação: '+new Date(s.quoted_at).toLocaleString('pt-BR'):'Validade da cotação: '+new Date(s.expires_at).toLocaleString('pt-BR')}{s.credential_revision!==null?' · revisão '+s.credential_revision:''}</strong><p>{provider==='99entrega'&&s.store_id?'Cenário individual · ':''}{s.current_credential===null?'Revisão da credencial não registrada':s.current_credential?'Credencial do cenário vigente':'Credencial histórica ou indisponível'} · Cotação registrada · Solicitação: {s.dispatch_recorded?'registrada':'sem evidência'} · Rastreamento: {s.tracking_recorded?'registrado':'sem evidência'} · Cancelamento e revisão: {s.cancellation_recorded?'registrados':s.cancellation_observed?'cancelamento observado; conciliação pendente':'sem evidência'}</p>{s.reservation_state&&<p>Reserva: {({not_reserved:'não reservada',reserved:'reservada',sending:'envio em andamento',submitted:'enviada',uncertain:'resultado incerto — não repetir',released:'encerrada'})[s.reservation_state]} · Janela da cotação/autorização: {s.scenario_window_open===true?'vigente':s.scenario_window_open===false?'encerrada':'não confirmada'}. A janela vigente não autoriza contratação por si só.</p>}{canPrepareSandboxReservation(report,s,storeId)&&<button type="button" disabled={busy} onClick={()=>void reserve(s)}>Preparar reserva de teste · {(s.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</button>}{canSendSandboxReservation(report,s,storeId)&&<button type="button" disabled={busy} onClick={()=>void send(s)}>Executar solicitação de teste</button>}{canCancelSandboxScenario(report,s,storeId)&&<button type="button" disabled={busy} onClick={()=>void cancel(s)}>Cancelar solicitação de teste</button>}{canUseStore99Scenario(report,s,storeId,'not_reserved')&&<button type="button" disabled={busy} onClick={()=>void actStore99(s,false)}>Preparar reserva da loja</button>}{canUseStore99Scenario(report,s,storeId,'reserved')&&<button type="button" disabled={busy} onClick={()=>void actStore99(s,true)}>Executar solicitação da loja</button>}{canUse99Scenario(report,s,'not_reserved')&&<button type="button" disabled={busy} onClick={()=>void act99(s,false)}>Preparar reserva 99Entrega · {(s.fee_cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</button>}{canUse99Scenario(report,s,'reserved')&&<button type="button" disabled={busy} onClick={()=>void act99(s,true)}>Executar solicitação 99Entrega</button>}{canCancelStore99Scenario(report,s,storeId)&&<button type="button" disabled={busy} onClick={()=>void cancel99(s,false)}>Cancelar solicitação da loja</button>}{canCancelStore99Scenario(report,s,storeId,true)&&<button type="button" disabled={busy} onClick={()=>void cancel99(s,true)}>Consultar confirmação da loja</button>}{canCancel99Scenario(report,s)&&<button type="button" disabled={busy} onClick={()=>void cancel99(s,false)}>Cancelar solicitação 99Entrega</button>}{canCancel99Scenario(report,s,true)&&<button type="button" disabled={busy} onClick={()=>void cancel99(s,true)}>Consultar confirmação 99Entrega</button>}</li>)}</ul>}</div>}<p>Disponibilidade comercial: {report.releaseAvailable===true?'liberada no registro':report.releaseAvailable===false?'não liberada':'não confirmada'}. Homologação completa não demonstrada por esta verificação.</p></div>}
 </section>;
}
