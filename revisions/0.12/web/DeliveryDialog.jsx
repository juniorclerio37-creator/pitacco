import React,{useEffect,useRef,useState} from 'react';
import {Bike,MapPin,CheckCircle2,Store,RefreshCw,X,Star} from 'lucide-react';
import {dispatchOptions,kmBetween,routeDestinationSummary,routeDestinationMessage} from './dispatchOptions.mjs';
import {orderAddress,publicOrderNumber} from './orderDisplay.mjs';
import {receiptItems} from './receiptItems.mjs';
import PartnerQuotePreview from './PartnerQuotePreview.jsx';
import IfoodShippingOrder,{shippingReserved} from './IfoodShippingOrder.jsx';
import {nativeIfoodCancelCandidate} from './partner-delivery-card.mjs';
export const sourceLabel=s=>({ifood:'iFood','99food':'99Food',keeta:'Keeta',proprio:'Cardápio próprio'}[s]||s);
export const deliveryLabel=d=>!d?'Aguardando aceite':d.logistics_provider==='marketplace'?`Entrega via ${sourceLabel(d.source)}`:d.status==='retirada'&&d.arrived_at?'Chegou ao cliente':({pendente:'Aguardando entregador',atribuida:'Entregador atribuído',aceita:'Em coleta',retirada:'Em entrega',entregue:'Entregue',cancelada:'Cancelada'}[d.status]||d.status);
export default function DeliveryDialog({client,order,storeId,deliveryId,onClose,onUpdate,dispatchOnly=false}){
 const ref=useRef(),[delivery,setDelivery]=useState(null),[couriers,setCouriers]=useState([]),[stops,setStops]=useState([]),[positions,setPositions]=useState([]),[selected,setSelected]=useState(''),[selectedPartner,setSelectedPartner]=useState(null),[confirm,setConfirm]=useState(false),[busy,setBusy]=useState(true),[error,setError]=useState(''),[notice,setNotice]=useState(''),[store,setStore]=useState(null);
 const load=async()=>{const results=await Promise.all([client.from('deliveries').select('*').eq('store_id',storeId),client.rpc('pitacco_store_couriers',{p_store:storeId}),client.rpc('pitacco_store_courier_positions',{p_store:storeId}),client.from('stores').select('*').eq('id',storeId)]);for(const r of results)if(r.error)throw r.error;setDelivery(results[0].data.find(d=>deliveryId?d.id===deliveryId:d.order_id===order.id)||null);setStops(results[0].data);setCouriers(results[1].data);setPositions(results[2].data);setStore(results[3].data[0]);return {delivery:results[0].data.find(d=>deliveryId?d.id===deliveryId:d.order_id===order.id)||null,stops:results[0].data,couriers:results[1].data,positions:results[2].data,store:results[3].data[0]};};
 useEffect(()=>{const focus=document.activeElement;ref.current.showModal();let live=true;load().catch(e=>live&&setError(e.message)).finally(()=>live&&setBusy(false));return()=>{live=false;focus?.focus()}},[]);
 async function act(fn){setBusy(true);setError('');try{await fn();await load();onUpdate?.()}catch(e){setError(e.message)}finally{setBusy(false)}}
 const active=c=>stops.filter(d=>d.courier_id===c&&!['entregue','cancelada'].includes(d.status)&&!d.capacity_released_at);
 const group=active(selected),prepared=order?.status==='accepted'&&order?.preparation_status==='ready',mayAssign=order.receipt?.logistics!=='retirada'&&prepared&&delivery?.logistics_provider==='loja'&&delivery.status==='pendente'&&!delivery.courier_id&&!shippingReserved(delivery);
 const hubEligible=mayAssign&&dispatchOnly&&order.source==='proprio'&&order.channel==='Delivery próprio';
 const mayManage=prepared&&delivery?.logistics_provider==='loja'&&['atribuida','aceita'].includes(delivery.status)&&!!delivery.courier_id&&!delivery.collected_at&&!delivery.capacity_released_at&&!shippingReserved(delivery);
 const options=dispatchOptions({couriers,positions,stops,store,manual:true});
 async function manage(action){if(actionLock.current||shippingBusy||busy)return;actionLock.current=true;try{await act(async()=>{
 const next=await load();if(!next.delivery||next.delivery.id!==delivery.id||next.delivery.courier_id!==delivery.courier_id)throw Error('A entrega mudou. Confira novamente.');
 const r=await client.rpc('pitacco_manage_own_delivery',{p_delivery:delivery.id,p_expected_courier:delivery.courier_id||null,p_new_courier:action==='reassign'?selected:null,p_action:action,p_confirm_deviation:confirm});if(r.error)throw r.error;
 setSelected('');setConfirm(false);setNotice(action==='remove'?'Entregador removido. O pedido continua ativo e a alocação automática está pausada neste pedido.':action==='resume'?'Alocação automática liberada para este pedido.':'Entregador realocado. O pedido permanece ativo.');
 });}finally{actionLock.current=false}}

 const recommended=options.find(x=>!x.blocked&&x.distance!==null);
 const choice=options.find(x=>x.c.id===selected);
 const formatKm=n=>n===null?'Distância indisponível':n.toFixed(1).replace('.',',')+' km';
 const clientDistance=kmBetween(store,delivery);
 const [shippingBusy,setShippingBusy]=useState(false);
 const actionLock=useRef(false);
 function selectOwn(id){
  if(actionLock.current||shippingBusy||busy)return;
  const next=options.find(x=>x.c.id===id);
  if(!next||next.blocked)return;
  setSelectedPartner(null);setSelected(id);setConfirm(false);
  // A courier with existing stops still requires the route/capacity safeguard.
  if(!next.jobs.length)void assign(id,false,true);
 }
 async function assign(id=selected,confirmed=confirm,fromSelection=false){
  if(actionLock.current||shippingBusy||busy||(!fromSelection&&selectedPartner))return;
  if(typeof id!=='string'||!id)return;
  actionLock.current=true;setBusy(true);setError('');
  let assigned=false;
  try{
    const latest=await load(),next=dispatchOptions({...latest,manual:true}).find(x=>x.c.id===id);
    if(!latest.delivery||latest.delivery.id!==delivery.id||latest.delivery.status!=='pendente'||latest.delivery.courier_id||latest.delivery.logistics_provider!=='loja'||shippingReserved(latest.delivery))throw Error('O pedido mudou de situação. Confira antes de despachar.');
    if(!next||next.blocked)throw Error('O entregador não está mais disponível.');
    const before=options.find(x=>x.c.id===id);
    if(!before||before.jobs.map(d=>d.id).sort().join(',')!==next.jobs.map(d=>d.id).sort().join(',')){setConfirm(false);throw Error('A rota mudou. Confira novamente.');}
    if(next.jobs.length&&!confirmed)throw Error('Confira a rota antes de confirmar.');
    const r=await client.rpc('assign_order_courier',{p_delivery:delivery.id,p_courier:id,p_confirm_deviation:confirmed});if(r.error)throw r.error;
    assigned=true;
    // The durable assignment is authoritative; a refresh failure must not
    // offer a second assignment. The shared board refreshes independently.
    try{await onUpdate?.()}finally{onClose?.()}
  }catch(e){if(!assigned)setError(e.message||'Não foi possível alocar. Tente novamente.')}
  finally{actionLock.current=false;if(!assigned)setBusy(false)}
 }
 function distance(c){const p=positions.find(p=>p.courier_id===c);if(!p||store?.latitude==null||store?.longitude==null)return 'Distância indisponível';const rad=Math.PI/180,a=Math.sin((p.latitude-store.latitude)*rad/2)**2+Math.cos(store.latitude*rad)*Math.cos(p.latitude*rad)*Math.sin((p.longitude-store.longitude)*rad/2)**2;return `${(6371*2*Math.asin(Math.sqrt(a))).toFixed(1)} km em linha reta`}
 return <dialog className={`delivery-dialog ${dispatchOnly?'dispatch-only':''}`} ref={ref} onCancel={onClose}><div className="modal-heading">{dispatchOnly&&<span className="dispatch-icon"><Bike size={23}/></span>}<div className="dispatch-title"><h2>{delivery?.courier_id||shippingReserved(delivery)||(order.source==='ifood'&&order.receipt?.ifood_shipping_state==='allocated')?'Gerenciar entrega':dispatchOnly?'Selecionar entregador':'Entrega e entregador'}</h2><span className="eyebrow">Pedido #{publicOrderNumber(order)} · {order.receipt?.customer||'Cliente'}{dispatchOnly&&receiptItems(order.receipt)[0]?' · '+receiptItems(order.receipt)[0].name:''}</span></div><button className="secondary" aria-label="Fechar detalhes" onClick={onClose}><X size={19}/></button></div><div className="modal-body">
 {dispatchOnly?<><div className="dispatch-summary"><span><CheckCircle2 size={14}/>{prepared?'Pronto para despacho':deliveryLabel(delivery)}</span><span><Store size={14}/>{delivery?.logistics_provider==='loja'?'Entrega própria':sourceLabel(order.source)}</span>{clientDistance!==null&&<span title="Distância em linha reta"><MapPin size={14}/>Cliente: {formatKm(clientDistance)}</span>}</div><p className="dispatch-address">{orderAddress(delivery?.address)||orderAddress(order.receipt?.address||order.receipt?.delivery_address)}</p></>:<><h3>{order.receipt?.customer||'Cliente'}</h3><p>{orderAddress(delivery?.address)||orderAddress(order.receipt?.address||order.receipt?.delivery_address)}</p><div className="detail-pills"><span>{sourceLabel(order.source)}</span><span>{deliveryLabel(delivery)}</span></div></>}
 {!dispatchOnly&&<div className="detail-summary"><b>Itens do pedido</b>{receiptItems(order.receipt).map((x,i)=><p key={i}>{x.quantity} × {x.name}</p>)}<p>Pagamento: {order.receipt?.courier_collection?.received===true
    ?'Recebido pelo entregador na entrega'
    :(order.receipt?.payment||'Não informado')} · {order.receipt?.courier_collection?.received===true
     ?'Cobrança registrada no financeiro': 'Confira a confirmação no financeiro'}.</p>{order.receipt?.notes&&<p>{order.receipt.notes}</p>}</div>}
 {error&&<p className="notice error" role="alert">{error}</p>}{notice&&<p className="notice" role="status">{notice}</p>}
 {busy&&<p>Atualizando informações…</p>}
 {!busy&&order?.status==='accepted'&&!prepared&&delivery?.logistics_provider==='loja'&&<p className="notice" role="status">O pedido ainda está em preparo. Marque como pronto na lista de pedidos para liberar a seleção do entregador.</p>}
 {!busy&&!delivery&&<p className="notice">{order.receipt?.logistics==='retirada'?'Retirada no balcão: este pedido não precisa de entregador.':'A entrega estará disponível após o aceite confirmado.'}</p>}
 {delivery?.status==='retirada'&&delivery?.logistics_provider==='loja'&&<p className="notice">Entrega em andamento. A conclusão será registrada após o entregador informar a chegada e validar o PIN ou foto aplicável. O gestor não pode ignorar essa comprovação.</p>}
 {delivery?.logistics_provider==='marketplace'&&<p className="notice">A logística pertence à plataforma. Não atribua outro entregador antes da confirmação de cancelamento logístico, quando disponível. {delivery.external_delivery_status||'Aguardando informações da integração oficial.'}</p>}
 {delivery?.courier_id&&<div className="delivery-choice"><h3>Entregador responsável</h3><p>{couriers.find(c=>c.id===delivery.courier_id)?.name||'Entregador vinculado'} · {deliveryLabel(delivery)}</p><small>Rota {delivery.batch_id?.slice(0,8)||'anterior'} · O pedido só passa a Em entrega após a saída confirmada no aplicativo do entregador.</small></div>}
 {mayManage&&<div className="delivery-choice"><h3>Alterar responsável pela entrega</h3><p>Disponível antes da coleta e da saída. Nenhuma destas ações cancela o pedido.</p>
 <label>Outro entregador próprio<select value={selected} disabled={busy||shippingBusy} onChange={e=>{setSelected(e.target.value);setConfirm(false)}}><option value="">Selecione</option>{options.filter(x=>x.c.id!==delivery.courier_id).map(x=><option key={x.c.id} value={x.c.id} disabled={x.blocked}>{x.c.name} · {x.jobs.length} pedido(s){x.blocked?' · Indisponível':''}</option>)}</select></label>
 {group.length>0&&<div className="notice">{group.map(x=><p key={x.id}>{x.customer_name} · {orderAddress(x.address)}</p>)}<label><input type="checkbox" checked={confirm} onChange={e=>setConfirm(e.target.checked)}/> Conferi o percurso, os prazos e a capacidade de transporte.</label></div>}
 <button type="button" disabled={busy||shippingBusy||!choice||choice.blocked||selected===delivery.courier_id||(group.length>0&&!confirm)} onClick={()=>manage('reassign')}>Realocar entregador próprio</button>{' '}
 <button type="button" className="secondary" disabled={busy||shippingBusy} onClick={()=>{if(window.confirm('Remover somente o entregador? O pedido continua ativo.'))manage('remove')}}>Remover entregador atual</button></div>}
 {mayAssign&&delivery.manual_dispatch_hold&&<div className="notice"><p>Alocação automática pausada neste pedido. Você pode selecionar um entregador manualmente ou liberar a automação.</p><button type="button" className="secondary" disabled={busy||shippingBusy} onClick={()=>manage('resume')}>Liberar alocação automática</button></div>}
 {shippingReserved(delivery)&&<p className="notice" role="status">Entrega reservada ao parceiro iFood. Aguarde a confirmação oficial.</p>}

 {mayAssign&&<><div className={'delivery-choice'+(dispatchOnly?' dispatch-own-priority':'')}><div className="dispatch-own-heading"><div><h3>Entregadores próprios</h3><p>Escolha um entregador da sua loja.</p></div>{dispatchOnly&&<span className="dispatch-own-tag">Prioridade</span>}</div>{dispatchOnly?<><div className="dispatch-list-tools"><small>Distâncias em linha reta da loja</small><button type="button" className="secondary" disabled={busy||shippingBusy} onClick={()=>act(load)}><RefreshCw size={13}/> Atualizar</button></div><div className="courier-options dispatch-options">{options.map(x=><label key={x.c.id} className={'courier-option dispatch-option'+(selected===x.c.id?' selected':'')+(x.blocked?' is-blocked':'')+(recommended?.c.id===x.c.id?' recommended':'')}>
 {recommended?.c.id===x.c.id&&<span className="dispatch-recommended"><Star size={11}/> Recomendado</span>}
 <input type="radio" name="courier" disabled={x.blocked||busy||shippingBusy} checked={selected===x.c.id} onChange={()=>selectOwn(x.c.id)}/>
 <span className="dispatch-courier-icon"><Bike size={18}/></span><span className="dispatch-courier-info"><b>{x.c.name}</b> <span className={'dispatch-status '+(!x.online?'offline':x.jobs.length?'route':'online')}>{!x.online?'Offline':x.inRoute?'Em entrega':x.full?'Limite automático atingido':x.jobs.length?'Em coleta':'Online agora'}</span><small>{x.jobs.length} pedido(s) ativo(s) · {formatKm(x.distance)}{x.distance!==null?' da loja':''}</small></span>
 <span className="dispatch-courier-note">{x.blocked?'Indisponível para despacho':x.jobs.length?'Rota em coleta · conferir percurso':'Sem rota ativa'}{x.fresh?<small>GPS há {x.age}s</small>:x.online?<small>GPS desatualizado — alocação manual disponível</small>:null}</span></label>)}
 {!options.length&&<p>Nenhum entregador próprio cadastrado.</p>}</div>
 {options.length>0&&!options.some(x=>!x.blocked)&&<p className="notice">Nenhum entregador disponível agora.</p>}
 {['automatico','misto'].includes(store?.dispatch_mode)&&<p className="dispatch-auto-note">Alocação automática ativa. Você também pode selecionar manualmente.</p>}</>:<><div className="courier-options">{options.map(x=>{const c=x.c,jobs=x.jobs,fresh=x.fresh,blocked=x.blocked;return <label className={'courier-option '+(selected===c.id?'selected':'')} key={c.id}><input type="radio" name="courier" disabled={blocked||busy} checked={selected===c.id} onChange={()=>selectOwn(c.id)}/><span><b>{c.name}</b><small>{c.available&&fresh?'Online · GPS recente':c.available?'GPS desatualizado':'Offline'} · {formatKm(options.find(x=>x.c.id===c.id)?.distance??null)}</small><small>{jobs.length} pedido(s) ativo(s) · {blocked?'Ocupado':jobs.length?'Rota em coleta '+(jobs[0].batch_id?.slice(0,8)||''):'Sem rota ativa'}</small></span></label>})}</div>{!couriers.length&&<p>Nenhum entregador cadastrado. Acesse Entregadores para cadastrar.</p>}
 </>}
 {group.length>0&&<div className="notice"><p>{routeDestinationMessage(routeDestinationSummary([delivery,...group]))}</p>{group.length+1>(store?.max_orders_per_trip||1)&&<p>Acima do limite automático. Confirme a capacidade de transporte antes de incluir o pedido.</p>}{group.map(d=><small className="route-stop" key={d.id}>{d.customer_name} · {d.address}</small>)}<label><input type="checkbox" checked={confirm} onChange={e=>setConfirm(e.target.checked)}/> Conferi o percurso, os prazos e a capacidade de transporte; autorizo a inclusão manual.</label></div>}
 {!dispatchOnly&&<button disabled={busy||shippingBusy||!choice||choice.blocked||(group.length>0&&!confirm)} onClick={()=>assign()}>Confirmar despacho</button>}</div>
 {hubEligible&&<PartnerQuotePreview key={storeId+':'+order.id} client={client} storeId={storeId} orderId={order.id} disabled={busy||shippingBusy} selectedQuoteId={selectedPartner} onSelectQuote={id=>{setSelectedPartner(id);if(id){setSelected('');setConfirm(false)}}}/>}
 {!hubEligible&&<>{order.source==='ifood'&&order.receipt?.ifood_test===true&&order.status==='accepted'&&delivery&&!delivery.courier_id&&delivery.status==='pendente'?<IfoodShippingOrder key={order.id} client={client} store={storeId} order={order.id} autoQuote={dispatchOnly&&mayAssign} prePickupEligible={nativeIfoodCancelCandidate(order,delivery)} disabled={busy} onBusy={setShippingBusy} onUpdate={()=>{load().catch(e=>setError(e.message));onUpdate?.()}}/>:mayAssign&&<div className="delivery-choice dispatch-partner"><h3>iFood Sob Demanda</h3><p>{order.source==='ifood'?'Cotação e contratação comercial aguardam liberação oficial do módulo Shipping.':'Envio de pedidos próprios pelo iFood Sob Demanda aguarda homologação do fluxo externo.'}</p><button type="button" className="secondary" disabled>Indisponível</button></div>}
 <div className="delivery-choice unavailable"><h3>Outras entregas sob demanda</h3><p>Uber Direct · 99 Entregas</p><span className="badge neutral">Integrações não configuradas</span><p>Não há cotação ou contratação disponível. Conecte um serviço oficial antes de solicitar uma entrega.</p></div></>}
 {order.source==='99food'?<p className="notice">Se a 99Food não informar coordenadas ou prazo, selecione um entregador próprio livre manualmente. A coleta só será registrada quando o entregador confirmar a saída.</p>:<details className="delivery-choice"><summary>Coordenadas e prazo para alocação automática</summary><p>Confira as coordenadas do endereço. Sem estes dados, a alocação automática fica aguardando validação.</p><form onSubmit={e=>{e.preventDefault();const f=new FormData(e.currentTarget);act(async()=>{const r=await client.rpc('save_delivery_location',{p_delivery:delivery.id,p_lat:Number(f.get('lat')),p_lng:Number(f.get('lng')),p_deadline:new Date(f.get('deadline')).toISOString()});if(r.error)throw r.error;setNotice('Destino e prazo salvos.')})}}><label className="field">Latitude<input name="lat" type="number" step="any" min="-90" max="90" defaultValue={delivery.latitude??''} required/></label><label className="field">Longitude<input name="lng" type="number" step="any" min="-180" max="180" defaultValue={delivery.longitude??''} required/></label><label className="field">Entregar até<input name="deadline" type="datetime-local" required/></label><button disabled={busy}>Salvar destino</button></form></details>}</>}
 </div><footer><button className="secondary" onClick={onClose}>{dispatchOnly&&mayAssign?'Cancelar':'Fechar'}</button>{dispatchOnly&&mayAssign&&<button type="button" className="dispatch-confirm" disabled={busy||shippingBusy||!!selectedPartner||!choice||choice.blocked||(group.length>0&&!confirm)} onClick={()=>assign()}>Confirmar entregador próprio</button>}</footer></dialog>
}
