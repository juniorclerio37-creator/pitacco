import {advanceOptionGroup} from './optionGroupAdvance.mjs';
import React,{useEffect,useRef,useState} from 'react';
import {readStaffKitchen,markStaffKitchenReady,readStaffHistory,cancelStaffOrder,readStaffDeliveries,staffReadModules,readStaffModule,registerStaffStockMovement,decideStaffOrder,reprintStaffOrder,readStaffDispatchCouriers,staffDispatchAction,setStaffProductVisibility,recordStaffExpense,confirmStaffCash,renameStaffCourier,createStaffCashPickup,createStaffCashCounter,createStaffAnonymousCounter,readStaffCounterPayments,staffCounterPaymentLabels,staffCounterTotal,normalizeStaffCart,staffVariant,pauseStaffStore,saveStaffCustomerNote,suspendStaffCoupon,withdrawStaffIfoodRequest,revokeOperationalStaff} from './staffKitchenClient.mjs';
import './staff-kitchen.css';
// Staged component; mount only after verified staff-identity routing.
function Modifiers({items,depth=0}){
 if(!Array.isArray(items)||depth>5||!items.length)return null;
 return <ul>{items.map((m,i)=><li key={i}>{m.group&&m.fraction?m.group+' '+m.fraction+': ':m.group?m.group+': ':m.quantity+' × '}{m.name}<Modifiers items={m.options} depth={depth+1}/></li>)}</ul>;
}
export default function StaffKitchenWorkspace({client,storeId,storeName,onExit,permissions=[]}){
 const [snapshot,setSnapshot]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false),[retry,setRetry]=useState(0);
 const scope=useRef(null),action=useRef(null);
 const [selectedView,setSelectedView]=useState(()=>permissions.includes('orders.create')&&!permissions.includes('orders.view')?'orders.create':'kitchen');
 const ordersAllowed=permissions.includes('orders.view');
 const deliveryAllowed=permissions.includes('delivery.view');
 const assignAllowed=deliveryAllowed&&permissions.includes('delivery.assign'),manageDeliveryAllowed=deliveryAllowed&&permissions.includes('delivery.manage');
 const [dispatchTarget,setDispatchTarget]=useState(null),[dispatchCourier,setDispatchCourier]=useState(''),[dispatchConfirm,setDispatchConfirm]=useState(false);
 const cancelAllowed=permissions.includes('orders.cancel');
 const acceptAllowed=permissions.includes('orders.accept');
 const reprintAllowed=permissions.includes('orders.reprint');
 const [reprintTarget,setReprintTarget]=useState(null),[reprintReason,setReprintReason]=useState('');
 const reprintAttempt=useRef(null);
 const [notice,setNotice]=useState('');
 const [rejectTarget,setRejectTarget]=useState(null),[rejectReason,setRejectReason]=useState('');
 const [cancelTarget,setCancelTarget]=useState(null),[cancelReason,setCancelReason]=useState('');
 const historyAllowed=permissions.includes('orders.history');
 const available=[...(ordersAllowed?[{id:'kitchen',label:'Pedidos'}]:[]),...(ordersAllowed&&historyAllowed?[{id:'history',label:'Histórico'}]:[]),...(deliveryAllowed?[{id:'delivery',label:'Entregas'}]:[]),...staffReadModules.filter(m=>permissions.includes(m.id))];
 const workspaceKey=available.some(m=>m.id===selectedView)?selectedView:available[0]?.id||'denied';
 const module=staffReadModules.find(m=>m.id===workspaceKey);
 const [page,setPage]=useState(0);
 const stockAttempt=useRef(null);
 const [stockTarget,setStockTarget]=useState(null);
 const canMoveStock=permissions.includes('inventory.manage')&&permissions.includes('inventory.view');
 const canEditCatalog=permissions.includes('catalog.manage')&&permissions.includes('catalog.view');
 const canRecordExpense=permissions.includes('finance.manage')&&permissions.includes('finance.view');
 const expenseAttempt=useRef(null);
 const [expenseOpen,setExpenseOpen]=useState(false);
 const [cashTarget,setCashTarget]=useState(null),[courierTarget,setCourierTarget]=useState(null);
 const cashAttempt=useRef(null);
 const createAttempt=useRef(null);
 const [cart,setCart]=useState([]);
 const [variant,setVariant]=useState(null),[chosen,setChosen]=useState([]);
 const [customerDraft,setCustomerDraft]=useState({customer:'',phone:'',notes:''});
 const [paymentTiming,setPaymentTiming]=useState('later');
 const [saleMode,setSaleMode]=useState('retirada');
 const [noCustomer,setNoCustomer]=useState(false);
 const [cashConfirmed,setCashConfirmed]=useState(false);
 const [counterMethods,setCounterMethods]=useState(null),[counterMethod,setCounterMethod]=useState('');
 const anonymousCounter=saleMode==='balcao'&&noCustomer;
 const counterOptions=counterMethods?.storeId===storeId?counterMethods.rows:null;
 const selectedCounterRule=counterOptions?.find(x=>x.method===counterMethod);
 const subtotalCents=cart.reduce((n,x)=>n+Math.round(Number(x.price)*100)*x.quantity,0);
 let displayedCents=subtotalCents;
 if(anonymousCounter){try{displayedCents=staffCounterTotal(subtotalCents,selectedCounterRule)}catch{displayedCents=0}}
 useEffect(()=>{if(!createAttempt.current)setCashConfirmed(false)},[displayedCents,counterMethod,selectedCounterRule?.revision]);
 useEffect(()=>{
  if(!anonymousCounter||!permissions.includes('orders.create'))return;
  const controller=new AbortController();let active=true;
  if(!createAttempt.current){setCounterMethods(null);setCounterMethod('')}
  readStaffCounterPayments(client,storeId,controller.signal).then(rows=>{if(!active||createAttempt.current)return;setCounterMethods({storeId,rows});setCounterMethod(rows[0]?.method||'')}).catch(()=>{if(active&&!createAttempt.current)setCounterMethods({storeId,rows:[]})});
  return()=>{active=false;controller.abort()};
 },[client,storeId,anonymousCounter,retry,permissions.includes('orders.create')]);
 const [orderConfirmation,setOrderConfirmation]=useState(null);
 const [noteTarget,setNoteTarget]=useState(null);
 const history=workspaceKey==='history',delivery=workspaceKey==='delivery';
 useEffect(()=>{
  const current={storeId,active:true,request:null};scope.current=current;
  setSnapshot(null);setError('');setBusy(false);setCancelTarget(null);setCancelReason('');setRejectTarget(null);setRejectReason('');setReprintTarget(null);setReprintReason('');action.current=null;
  async function read(){
   if(!current.active||current.request||document.visibilityState==='hidden')return;
   const controller=new AbortController();current.request=controller;
   const timeout=setTimeout(()=>controller.abort(),10000);
   try{
    if(workspaceKey==='denied')throw Error('Sem permissão');
    const rows=await (module?readStaffModule(client,storeId,module.id,page*50,controller.signal):(delivery?readStaffDeliveries:history?readStaffHistory:readStaffKitchen)(client,storeId,controller.signal));
    const couriers=delivery&&assignAllowed?await readStaffDispatchCouriers(client,storeId,controller.signal):[];
    if(current.active&&scope.current===current&&!controller.signal.aborted){setSnapshot({storeId,workspaceKey,page,rows,couriers});setError('')}
   }catch{
    if(current.active&&scope.current===current){setSnapshot(null);setError('Acesso ou conexão indisponível. Confirme suas permissões.')}
   }finally{clearTimeout(timeout);if(current.request===controller)current.request=null}
  }
  void read();const timer=setInterval(read,module?30000:5000);
  const onVisible=()=>{if(document.visibilityState==='hidden'){setSnapshot(null);current.request?.abort()}else void read()};
  document.addEventListener('visibilitychange',onVisible);
  return()=>{current.active=false;current.request?.abort();clearInterval(timer);document.removeEventListener('visibilitychange',onVisible);if(scope.current===current)scope.current=null};
 },[client,storeId,retry,workspaceKey,page,assignAllowed]);
 async function moveStock(event,row){
  event.preventDefault();const current=scope.current;
  if(!canMoveStock||!current?.active||current.storeId!==storeId||action.current)return;
  const data=new FormData(event.currentTarget),quantity=Number(data.get('quantity'))*(data.get('direction')==='saida'?-1:1),reason=String(data.get('reason')).trim();
  if(!window.confirm('Confirmar movimentação de estoque?'))return;
  const payload=JSON.stringify([storeId,row.id,quantity,reason]);
  if(stockAttempt.current?.payload!==payload)stockAttempt.current={payload,id:crypto.randomUUID()};
  const ticket={};action.current=ticket;setBusy(true);
  try{
   await registerStaffStockMovement(client,storeId,row.id,stockAttempt.current.id,quantity,reason);
   stockAttempt.current=null;
   if(scope.current===current){setStockTarget(null);setSnapshot(null);setRetry(n=>n+1)}
  }catch{if(scope.current===current)setError('Movimentação não confirmada. Confira os dados e tente novamente sem alterá-los.')}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 async function reprint(row){
  const current=scope.current;
  if(!reprintAllowed||!current?.active||current.storeId!==storeId||action.current)return;
  const reason=reprintReason.trim(),payload=JSON.stringify([storeId,row.id,reason]);
  if(reason.length<5||!window.confirm('Solicitar uma segunda via na impressora configurada da loja?'))return;
  if(reprintAttempt.current?.payload!==payload)reprintAttempt.current={payload,id:crypto.randomUUID()};
  const ticket={};action.current=ticket;setBusy(true);setNotice('');
  try{await reprintStaffOrder(client,storeId,row,reprintAttempt.current.id,reason);
   reprintAttempt.current=null;
   if(scope.current===current){setReprintTarget(null);setReprintReason('');setNotice('Segunda via enviada à fila de impressão. A saída física depende do dispositivo configurado.');}
  }catch{if(scope.current===current)setError('Não foi possível confirmar a solicitação. Repita com o mesmo motivo.')}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 async function dispatch(row,kind){
  const current=scope.current;
  const newId=['assign','reassign'].includes(kind)?dispatchCourier:null;
  if(!current?.active||current.storeId!==storeId||action.current||(['assign','reassign'].includes(kind)?!assignAllowed:!manageDeliveryAllowed))return;
  if(!window.confirm('Confirmar alteração da entrega?'))return;
  const ticket={};action.current=ticket;setBusy(true);
  try{await staffDispatchAction(client,storeId,row,kind,newId,dispatchConfirm);if(scope.current===current){setDispatchTarget(null);setDispatchCourier('');setDispatchConfirm(false);setSnapshot(null);setRetry(n=>n+1)}}
  catch{if(scope.current===current){setSnapshot(null);setError('Entrega alterada ou operação indisponível. Atualize e confira a rota.')}}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 async function adminWrite(run,success){
  const current=scope.current;
  if(!current?.active||current.storeId!==storeId||action.current)return false;
  const ticket={};action.current=ticket;setBusy(true);setNotice('');
  try{await run();if(scope.current===current){setSnapshot(null);setRetry(n=>n+1);setNotice(success)}return true}
  catch{if(scope.current===current)setError('Operação não confirmada. Atualize e confira os dados antes de tentar novamente.');return false}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 async function recordExpense(event){
  event.preventDefault();if(!canRecordExpense||busy||action.current)return;
  const data=new FormData(event.currentTarget),description=String(data.get('description')).trim(),amount=Number(data.get('amount'));
  if(!window.confirm('Confirmar lançamento da despesa?'))return;
  const payload=JSON.stringify([storeId,description,amount]);
  if(expenseAttempt.current?.payload!==payload)expenseAttempt.current={payload,id:crypto.randomUUID()};
  const ok=await adminWrite(()=>recordStaffExpense(client,storeId,expenseAttempt.current.id,description,amount),'Despesa registrada.');
  if(ok){expenseAttempt.current=null;setExpenseOpen(false)}
 }
 async function receiveCash(event,row){
  event.preventDefault();if(busy||action.current||!permissions.includes('cash.manage'))return;
  const reference=String(new FormData(event.currentTarget).get('reference')).trim();
  if(!window.confirm('Confirme apenas se recebeu integralmente o valor em dinheiro na retirada.'))return;
  const payload=JSON.stringify([storeId,row.id,row.amount,reference]);
  if(cashAttempt.current?.payload!==payload)cashAttempt.current={payload,id:crypto.randomUUID()};
  const ok=await adminWrite(()=>confirmStaffCash(client,storeId,row,cashAttempt.current.id,reference),'Recebimento manual registrado.');
  if(ok){cashAttempt.current=null;setCashTarget(null)}
 }
 async function renameCourier(event,row){
  event.preventDefault();if(busy||action.current||!permissions.includes('couriers.manage'))return;
  const name=String(new FormData(event.currentTarget).get('name')).trim();
  const ok=await adminWrite(()=>renameStaffCourier(client,storeId,row,name),'Nome atualizado.');
  if(ok)setCourierTarget(null);
 }
 function addCart(row,options){
  if(busy||action.current||createAttempt.current)return;
  if(options===undefined&&row.option_groups?.length){setVariant(row);setChosen([]);return}
  let line;try{line=staffVariant(row,options??[])}catch(e){setError(e.message);return}
  const existing=cart.find(x=>x.key===line.key);
  if((existing?.quantity||0)>=20||(!existing&&cart.length>=20)||cart.reduce((n,x)=>n+x.quantity,0)>=100){setError('Limite de itens atingido. Confira o carrinho.');return;}
  setCart(items=>existing?items.map(x=>x.key===line.key?{...x,quantity:x.quantity+1}:x):[...items,line]);
  setVariant(null);setChosen([]);setError('');
 }
 async function createPickup(event){
  event.preventDefault();if(busy||action.current||orderConfirmation||!permissions.includes('orders.create'))return;
  let items;try{items=normalizeStaffCart(cart)}catch(e){setError(e.message);return}
  const anonymous=saleMode==='balcao'&&noCustomer;
  const customer=anonymous?'':customerDraft.customer.trim(),phone=anonymous?'':customerDraft.phone.trim(),notes=customerDraft.notes.trim();
  if((!anonymous&&(customer.length<2||customer.length>120||!(/^[0-9]{10,13}$/).test(phone.replace(/[^0-9]/g,''))))||notes.length>240){setError('Confira os dados do cliente.');return}
  const expectedCents=displayedCents,method=anonymous?counterMethod:'dinheiro',revision=anonymous?selectedCounterRule?.revision:0;
  if(anonymous&&!selectedCounterRule){setError('Selecione uma forma de pagamento disponível.');return}
  if(!Number.isSafeInteger(expectedCents)||expectedCents<=0){setError('Confira o total.');return}
  if(paymentTiming==='now'&&!cashConfirmed){setError('Confirme que recebeu o valor integral na forma escolhida.');return}
  const payload=JSON.stringify([storeId,saleMode,anonymous,items,customer,phone,notes,paymentTiming,expectedCents,method,revision]);
  if(createAttempt.current&&createAttempt.current.payload!==payload){setError('Pedido anterior não confirmado. Peça ao responsável da loja para verificar antes de alterar a solicitação.');return}
  if(!createAttempt.current)createAttempt.current={payload,id:crypto.randomUUID()};

  const current=scope.current;
  if(!current?.active||current.storeId!==storeId)return;
  const ticket={};action.current=ticket;setBusy(true);setNotice('');setError('');
  try{
   const orderId=await (anonymous?createStaffAnonymousCounter(client,storeId,createAttempt.current.id,items,notes,method,expectedCents,revision):saleMode==='balcao'?createStaffCashCounter(client,storeId,createAttempt.current.id,items,customer,phone,notes,anonymous,expectedCents):createStaffCashPickup(client,storeId,createAttempt.current.id,items,customer,phone,notes,paymentTiming,expectedCents));
   if(scope.current!==current||!current.active)return;
   createAttempt.current=null;
   setOrderConfirmation({storeId,orderId,totalCents:expectedCents,timing:paymentTiming,saleMode,anonymous,method,units:cart.reduce((n,x)=>n+x.quantity,0)});
   setCart([]);setVariant(null);setChosen([]);setCustomerDraft({customer:'',phone:'',notes:''});setPaymentTiming('later');setCashConfirmed(false);setSaleMode('retirada');setNoCustomer(false);
  }catch{if(scope.current===current&&current.active)setError('Pedido não confirmado. Repita a mesma solicitação ou peça ao responsável da loja para verificar antes de descartar.');}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}

 }
 async function saveCustomerNote(event,row){
  event.preventDefault();if(busy||action.current||!permissions.includes('customers.manage')||!permissions.includes('customers.view'))return;
  const note=String(new FormData(event.currentTarget).get('note')).trim();
  const ok=await adminWrite(()=>saveStaffCustomerNote(client,storeId,row,note),'Observação salva.');
  if(ok)setNoteTarget(null);
 }
 async function ready(row,reason,decision){
  const current=scope.current;
  if(!current||!current.active||current.storeId!==storeId||action.current)return;
  const ticket={};action.current=ticket;setBusy(true);
  try{if(decision)await decideStaffOrder(client,storeId,row,decision,reason);else if(reason===undefined)await markStaffKitchenReady(client,storeId,row);else await cancelStaffOrder(client,storeId,row,reason);if(scope.current===current){setSnapshot(null);setRetry(n=>n+1)}}
  catch{if(scope.current===current){setSnapshot(null);setError('Não foi possível concluir a ação. Atualize a lista e confira as permissões.');}}
  finally{if(scope.current===current&&action.current===ticket){action.current=null;setBusy(false)}}
 }
 const rows=snapshot?.storeId===storeId&&snapshot.workspaceKey===workspaceKey&&snapshot.page===page?snapshot.rows:null;
 if(orderConfirmation?.storeId===storeId&&permissions.includes('orders.create'))return <main className="staff-kitchen staff-order-confirmation" aria-label="Confirmação do pedido">
  <div className="staff-kitchen-heading"><div><img src="/pitacco-windows-icon.svg" alt="Pitacco"/><strong>{storeName}</strong></div><button className="secondary" onClick={onExit}>Sair</button></div>
  <section className="staff-kitchen-card staff-order-success" role="status" aria-live="polite">
   <span className="staff-order-success-icon" aria-hidden="true">✓</span>
   <h1>Pedido enviado com sucesso!</h1>
   <p>O pedido já foi registrado no sistema da loja. Ele seguirá o fluxo normal de atendimento, conforme as configurações de aceite e impressão do estabelecimento.</p>
   <dl><div><dt>Referência</dt><dd>{orderConfirmation.orderId.slice(0,8).toUpperCase()}</dd></div><div><dt>Modalidade</dt><dd>{orderConfirmation.saleMode==='balcao'?'Balcão':'Retirada'}</dd></div><div><dt>Quantidade</dt><dd>{orderConfirmation.units} unidade(s)</dd></div><div><dt>Total</dt><dd>{(orderConfirmation.totalCents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</dd></div><div><dt>Pagamento</dt><dd>{orderConfirmation.timing==='now'?'Pago · '+staffCounterPaymentLabels[orderConfirmation.method]:'A cobrar na retirada'}</dd></div></dl>
   <button type="button" onClick={()=>{setOrderConfirmation(null);setSnapshot(null);setPage(0);setRetry(n=>n+1)}}>Novo pedido</button>
   {ordersAllowed&&<button type="button" className="secondary" onClick={()=>{setOrderConfirmation(null);setSnapshot(null);setPage(0);setSelectedView('kitchen');setRetry(n=>n+1)}}>Ver pedidos</button>}
  </section>
 </main>;
 return <main className="staff-kitchen" aria-label="Área restrita de operação">
 <div className="staff-kitchen-heading"><div><img src="/pitacco-windows-icon.svg" alt="Pitacco"/><div><strong>{storeName}</strong><small>{module||deliveryAllowed?'Operação · acesso individual':historyAllowed||cancelAllowed||acceptAllowed?'Pedidos · acesso individual':'Cozinha · acesso individual'}</small></div></div><button className="secondary" onClick={onExit}>Sair</button></div>
 <div className="staff-kitchen-toolbar"><h2>{module?module.label:delivery?'Entregas em andamento':history?'Histórico de pedidos':cancelAllowed||acceptAllowed?'Pedidos em andamento':'Pedidos em preparo'}</h2><button className="secondary" disabled={busy} onClick={()=>setRetry(n=>n+1)}>Atualizar</button></div>
 {available.length>1&&<div className="staff-kitchen-toolbar" aria-label="Áreas autorizadas">
 {available.map(m=><button key={m.id} className="secondary" disabled={busy} aria-pressed={workspaceKey===m.id} onClick={()=>{setStockTarget(null);setExpenseOpen(false);setCashTarget(null);setCourierTarget(null);setVariant(null);setChosen([]);setNoteTarget(null);setDispatchTarget(null);setDispatchCourier('');setDispatchConfirm(false);setPage(0);setSelectedView(m.id)}}>{m.label}</button>)}
 </div>}
 {module&&<p>{module.id==='reports.view'?'Vendas brutas por dia nos últimos 30 dias. Não é relatório de lucro ou caixa.':module.id==='cash.view'?'Recebimentos registrados por dia nos últimos 30 dias. Não representa saldo físico do caixa.':module.id==='finance.view'?'Resumo financeiro dos últimos 30 dias. Vendas e recebimentos são medidas diferentes.':module.id==='integrations.manage'?'Situação cadastrada, não teste de conexão. Sem acesso a credenciais ou ativação.':module.id==='staff.manage'?'Revogar acesso de funcionários operacionais. Apenas o gestor pode conceder permissões.':module.id==='customers.manage'?'Observações internas de clientes próprios. Não registre dados sensíveis.':module.id==='loyalty.manage'?'Consulta e suspensão de cupons públicos; sem alteração de saldos ou recompensas.':module.id==='orders.create'?'Balcão sem cliente: formas presenciais habilitadas. Balcão identificado e retirada: dinheiro. Produtos e complementos comuns.':module.id==='store.settings'?'Pausar ou retomar pedidos do cardápio digital, preservando os horários.':module.id==='cash.manage'?'Somente pedidos próprios aceitos, de retirada, com dinheiro ainda não confirmado.':module.id==='couriers.manage'?'Frota própria · edição de nome de exibição.':module.id==='catalog.view'&&canEditCatalog?'Cardápio · controle de publicação autorizado.':module.id==='inventory.view'&&canMoveStock?'Estoque · entradas e saídas autorizadas.':'Consulta somente leitura · 50 registros por página.'}</p>}
 {module&&<div className="staff-kitchen-toolbar"><button className="secondary" disabled={page===0||!rows} onClick={()=>setPage(p=>p-1)}>Anterior</button><span>Página {page+1}</span><button className="secondary" disabled={!rows||rows.length<50||page>=20000} onClick={()=>setPage(p=>p+1)}>Próxima</button></div>}
 {module?.id==='finance.view'&&canRecordExpense&&<><button className="secondary" disabled={busy} onClick={()=>setExpenseOpen(v=>!v)}>Registrar despesa</button>{expenseOpen&&<form className="staff-kitchen-card" onSubmit={e=>void recordExpense(e)}><label>Descrição<input name="description" required minLength={3} maxLength={240} disabled={busy}/></label><label>Valor (R$)<input name="amount" type="number" required min="0.01" max="1000000" step="0.01" disabled={busy}/></label><button disabled={busy}>Registrar</button><button className="secondary" type="button" disabled={busy} onClick={()=>setExpenseOpen(false)}>Voltar</button></form>}</>}
 {history&&<p>Últimos 30 dias · até 100 pedidos finalizados, cancelados ou recusados.</p>}
 {error&&<p role="alert">{error}</p>}
 {notice&&<p role="status">{notice}</p>}
 {!rows&&!error&&<p role="status">Consultando dados autorizados…</p>}
 {rows&&!rows.length&&<p>{module?'Nenhum registro nesta página.':delivery?'Nenhuma entrega em andamento.':history?'Nenhum pedido no histórico.':'Nenhum pedido em preparo ou pronto.'}</p>}
 {module?.id==='orders.create'&&variant&&<section className="staff-kitchen-card" aria-label="Configurar complementos"><h3>{variant.name}</h3>
 <div data-option-flow>{variant.option_groups.filter(g=>Number(g.max)>0&&(g.options.length||Number(g.min)>0)).map(g=><fieldset key={g.id} data-option-step><legend>{g.name} · {g.min} a {g.max}</legend>{g.options.map(o=><label key={o.id}><input type="checkbox" checked={chosen.includes(o.id)} disabled={busy||!!createAttempt.current||(!chosen.includes(o.id)&&g.options.filter(x=>chosen.includes(x.id)).length>=Number(g.max))} onChange={e=>{const checked=e.target.checked,before=g.options.filter(x=>chosen.includes(x.id)).length;if(checked&&before>=Number(g.max))return;setChosen(v=>checked?[...new Set([...v,o.id])]:v.filter(id=>id!==o.id));if(checked&&!chosen.includes(o.id))advanceOptionGroup(e.currentTarget,before,before+1,g.max)}}/>{o.name} · {Number(o.price).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</label>)}</fieldset>)}</div>
 <button type="button" disabled={busy||!!createAttempt.current||!variant.option_groups.every(g=>{const n=g.options.filter(o=>chosen.includes(o.id)).length;return n>=Number(g.min)&&n<=Number(g.max)})} onClick={()=>addCart(variant,chosen)}>Adicionar combinação</button><button type="button" className="secondary" onClick={()=>{setVariant(null);setChosen([])}}>Voltar</button></section>}
 {module?.id==='orders.create'&&cart.length>0&&<section className="staff-kitchen-card"><h3>Novo pedido · {cart.reduce((n,x)=>n+x.quantity,0)} unidade(s)</h3><form onSubmit={e=>void createPickup(e)}>
 {cart.map(x=><div key={x.key} className="staff-kitchen-toolbar"><span>{x.name}{x.names.length>0&&<small> · {x.names.join(', ')}</small>}</span><label>Qtd.<input aria-label={'Quantidade '+x.name} type="number" min="1" max="20" step="1" required value={x.quantity} disabled={busy||!!createAttempt.current} onChange={e=>setCart(items=>items.map(i=>i.key===x.key?{...i,quantity:Number(e.target.value)}:i))}/></label><button type="button" className="secondary" disabled={busy||!!createAttempt.current} onClick={()=>setCart(items=>items.filter(i=>i.key!==x.key))}>Remover</button></div>)}
 <p>Total: {displayedCents>0?(displayedCents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'}):'Aguardando forma de pagamento'}. Valor final validado no servidor.</p>
 <label>Modalidade<select value={saleMode} disabled={busy||!!createAttempt.current} onChange={e=>{const mode=e.target.value;setSaleMode(mode);setNoCustomer(false);setPaymentTiming(mode==='balcao'?'now':'later');setCashConfirmed(false)}}><option value="retirada">Retirada</option><option value="balcao">Balcão</option></select></label>
 {saleMode==='balcao'&&<label><input type="checkbox" checked={noCustomer} disabled={busy||!!createAttempt.current} onChange={e=>{setNoCustomer(e.target.checked);setCustomerDraft(d=>({...d,customer:'',phone:''}))}}/> Sem cliente</label>}
 {saleMode==='balcao'&&noCustomer?<p>Venda rápida, sem nome ou telefone. Não cria cadastro nem pontos Fideliza+.</p>:<>
 <label>Cliente<input required minLength={2} maxLength={120} value={customerDraft.customer} disabled={busy||!!createAttempt.current} onChange={e=>setCustomerDraft(d=>({...d,customer:e.target.value}))}/></label>
 <label>Telefone<input type="tel" required value={customerDraft.phone} disabled={busy||!!createAttempt.current} onChange={e=>setCustomerDraft(d=>({...d,phone:e.target.value}))}/></label>
 </>}
 <label>Observações<textarea maxLength={240} value={customerDraft.notes} disabled={busy||!!createAttempt.current} onChange={e=>setCustomerDraft(d=>({...d,notes:e.target.value}))}/></label>
 {anonymousCounter&&<><label>Forma de pagamento<select required value={counterMethod} disabled={busy||!!createAttempt.current||!counterOptions?.length} onChange={e=>{setCounterMethod(e.target.value);setCashConfirmed(false)}}><option value="">Selecione</option>{counterOptions?.map(x=><option key={x.method} value={x.method}>{staffCounterPaymentLabels[x.method]}</option>)}</select></label>{!counterOptions?.length&&<p role="status">{counterOptions?'Nenhuma forma disponível. Confira a configuração com o lojista.':'Carregando formas de pagamento…'}</p>}{selectedCounterRule&&selectedCounterRule.adjustment_bps!==0&&<p>Ajuste no pagamento: {(selectedCounterRule.adjustment_bps/100).toLocaleString('pt-BR')}%.</p>}</>}
 <label>{anonymousCounter?'Momento do pagamento':'Pagamento em dinheiro'}<select value={paymentTiming} disabled={busy||!!createAttempt.current} onChange={e=>{setPaymentTiming(e.target.value);setCashConfirmed(false)}}>{saleMode==='retirada'&&<option value="later">Pagar na retirada</option>}<option value="now">Pago no ato</option></select></label>
 {paymentTiming==='now'&&<label><input type="checkbox" required checked={cashConfirmed} disabled={busy||!!createAttempt.current} onChange={e=>setCashConfirmed(e.target.checked)}/> Confirmo que recebi o valor integral na forma selecionada.</label>}
 <button disabled={busy||(paymentTiming==='now'&&!cashConfirmed)||(anonymousCounter&&(!selectedCounterRule||displayedCents<=0))}>{busy?'Enviando pedido…':createAttempt.current?'Tentar confirmar o mesmo pedido':'Finalizar pedido'}</button>
 <button type="button" className="secondary" disabled={busy} onClick={()=>{if(createAttempt.current&&!window.confirm('Peça ao responsável da loja para confirmar se o pedido já foi registrado. Descartar sem confirmação pode causar duplicidade. Descartar mesmo assim?'))return;createAttempt.current=null;setCart([]);setCustomerDraft({customer:'',phone:'',notes:''});setPaymentTiming('later');setCashConfirmed(false);setSaleMode('retirada');setNoCustomer(false);}}>Descartar pedido</button></form></section>}
 <div className="staff-kitchen-grid">{module?rows?.map(row=><article key={row.id} className="staff-kitchen-card"><h3>{module.id==='cash.manage'?'#'+row.number:module.id==='reports.view'||module.id==='cash.view'?row.day:module.id==='finance.view'?({vendas:'Vendas brutas',taxas:'Taxas',recebimentos:'Recebimentos',despesas:'Despesas',acertos_entregadores:'Acertos de entregadores'}[row.metric]||'Indicador'):row.name}</h3>{module.id==='catalog.view'&&<><p>{Number(row.price).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})} · {row.active?'Ativo no cardápio':'Inativo'}</p>{canEditCatalog&&<button className="secondary" disabled={busy} onClick={()=>{if(window.confirm(row.active?'Ocultar produto do cardápio?':'Publicar produto no cardápio?'))void adminWrite(()=>setStaffProductVisibility(client,storeId,row,!row.active),'Disponibilidade atualizada.')}}>{row.active?'Ocultar produto':'Publicar produto'}</button>}</>}{module.id==='inventory.view'&&<><p>Saldo: {row.balance} {row.unit} · Mínimo: {row.minimum} {row.unit}</p>{canMoveStock&&<button className="secondary" disabled={busy} onClick={()=>setStockTarget(row.id)}>Movimentar estoque</button>}{canMoveStock&&stockTarget===row.id&&<form onSubmit={e=>void moveStock(e,row)}><label>Tipo<select name="direction" disabled={busy}><option value="entrada">Entrada</option><option value="saida">Saída</option></select></label><label>Quantidade ({row.unit})<input name="quantity" type="number" min="0.001" max="1000000" step="0.001" required disabled={busy}/></label><label>Motivo<input name="reason" minLength={3} maxLength={240} required disabled={busy}/></label><button disabled={busy}>Registrar</button><button type="button" className="secondary" disabled={busy} onClick={()=>setStockTarget(null)}>Voltar</button></form>}</>}{module.id==='customers.view'&&<p>{row.phone||'Sem telefone cadastrado'}</p>}{module.id==='integrations.manage'&&<><p>{{requested_enabled:'Habilitação solicitada',not_requested:'Não solicitada',configured:'Vínculo cadastrado',not_configured:'Sem vínculo cadastrado',pending:'Pendente',awaiting:'Em análise',active:'Ativa',rejected:'Encerrada ou recusada'}[row.state]||'Indisponível'}</p>{row.can_withdraw===true&&<button disabled={busy} className="secondary" onClick={()=>{if(window.confirm('Encerrar esta solicitação iFood ainda não analisada?'))void adminWrite(()=>withdrawStaffIfoodRequest(client,storeId,row),'Solicitação encerrada.')}}>Encerrar solicitação</button>}</>}{module.id==='staff.manage'&&<><p>Acesso operacional ativo</p><button disabled={busy} className="secondary" onClick={()=>{if(window.confirm('Revogar o acesso deste funcionário à loja? Apenas o gestor poderá reativá-lo.'))void adminWrite(()=>revokeOperationalStaff(client,storeId,row),'Acesso revogado.')}}>Revogar acesso</button></>}{module.id==='customers.manage'&&<><p>{row.phone}</p><p>{row.note||'Sem observação interna'}</p><button className="secondary" disabled={busy} onClick={()=>setNoteTarget(row.id)}>Editar observação</button>{noteTarget===row.id&&<form onSubmit={e=>void saveCustomerNote(e,row)}><label>Observação operacional<textarea name="note" defaultValue={row.note} maxLength={240} disabled={busy}/></label><button disabled={busy}>Salvar</button><button type="button" className="secondary" disabled={busy} onClick={()=>setNoteTarget(null)}>Voltar</button></form>}</>}{module.id==='loyalty.manage'&&<><p>{row.title} · {row.active?'Ativo':'Suspenso'}</p>{row.active&&<button className="secondary" disabled={busy} onClick={()=>{if(window.confirm('Suspender este cupom para novas utilizações?'))void adminWrite(()=>suspendStaffCoupon(client,storeId,row),'Cupom suspenso.')}}>Suspender cupom</button>}</>}{module.id==='orders.create'&&<><p>{Number(row.price).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</p><button className="secondary" disabled={busy||!!createAttempt.current} onClick={()=>addCart(row)}>{row.option_groups?.length?'Escolher complementos':'Adicionar ao pedido'}</button></>}{module.id==='store.settings'&&<><p>{row.paused?'Recebimento pausado':'Recebimento conforme horário cadastrado'} · {row.accepts_scheduled?'Agendamento habilitado':'Agendamento desabilitado'}</p><button disabled={busy} className="secondary" onClick={()=>{if(window.confirm(row.paused?'Retomar o recebimento conforme horário cadastrado?':'Pausar novos pedidos do cardápio digital, inclusive agendamentos?'))void adminWrite(()=>pauseStaffStore(client,storeId,row,!row.paused),'Funcionamento atualizado.')}}>{row.paused?'Retomar recebimento':'Pausar recebimento'}</button></>}{module.id==='cash.manage'&&<><p>{Number(row.amount).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</p><button className="secondary" disabled={busy} onClick={()=>setCashTarget(row.id)}>Confirmar dinheiro recebido</button>{cashTarget===row.id&&<form onSubmit={e=>void receiveCash(e,row)}><label>Referência do recebimento<input name="reference" required minLength={5} maxLength={240} disabled={busy}/></label><button disabled={busy}>Confirmar recebimento</button><button type="button" className="secondary" disabled={busy} onClick={()=>setCashTarget(null)}>Voltar</button></form>}</>}{module.id==='couriers.manage'&&<><p>{row.active?'Ativo':'Inativo'} · {row.available?'Disponível':'Indisponível'}</p><button className="secondary" disabled={busy} onClick={()=>setCourierTarget(row.id)}>Editar nome</button>{courierTarget===row.id&&<form onSubmit={e=>void renameCourier(e,row)}><label>Nome<input name="name" required minLength={2} maxLength={120} defaultValue={row.name} disabled={busy}/></label><button disabled={busy}>Salvar</button><button type="button" className="secondary" disabled={busy} onClick={()=>setCourierTarget(null)}>Voltar</button></form>}</>}{module.id==='reports.view'&&<p>{row.orders} pedidos · {Number(row.gross).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</p>}{['cash.view','finance.view'].includes(module.id)&&<p>{row.entries} registros · {Number(row.amount).toLocaleString('pt-BR',{style:'currency',currency:'BRL'})}</p>}</article>):delivery?rows?.map(row=><article key={row.id} className="staff-kitchen-card"><div className="staff-kitchen-toolbar"><h3>#{row.number}</h3><span>{{pendente:'Aguardando',atribuida:'Alocada',aceita:'Aceita',retirada:'Em entrega'}[row.status]||'Em andamento'}</span></div><p>{row.provider==='marketplace'?'Entrega parceira':'Entrega própria'} · {row.assigned?'Entregador alocado':'Sem entregador alocado'}</p><small>{row.source==='ifood'?'iFood':row.source==='proprio'?'Pedido próprio':row.source}</small>
 {row.can_dispatch&&assignAllowed&&<button className="secondary" disabled={busy} onClick={()=>{setDispatchTarget(row.id);setDispatchCourier('');setDispatchConfirm(false)}}>{row.assigned?'Realocar entregador':'Alocar entregador'}</button>}
 {row.can_dispatch&&assignAllowed&&dispatchTarget===row.id&&<form onSubmit={e=>{e.preventDefault();void dispatch(row,row.assigned?'reassign':'assign')}}><label>Entregador<select required value={dispatchCourier} disabled={busy} onChange={e=>setDispatchCourier(e.target.value)}><option value="">Selecione</option>{(snapshot?.couriers||[]).filter(c=>c.id!==row.courier_id).map(c=><option key={c.id} value={c.id}>{c.name}</option>)}</select></label><label><input type="checkbox" checked={dispatchConfirm} onChange={e=>setDispatchConfirm(e.target.checked)}/>Confirmo possível desvio se agrupar em rota existente</label><button disabled={busy||!dispatchCourier}>Confirmar</button><button className="secondary" type="button" disabled={busy} onClick={()=>setDispatchTarget(null)}>Voltar</button></form>}
 {row.can_dispatch&&manageDeliveryAllowed&&row.assigned&&<button className="secondary" disabled={busy} onClick={()=>void dispatch(row,'remove')}>Retirar entregador</button>}
 {row.can_dispatch&&manageDeliveryAllowed&&!row.assigned&&row.hold&&<button className="secondary" disabled={busy} onClick={()=>void dispatch(row,'resume')}>Retomar alocação automática</button>}
 </article>):rows?.map(row=><article key={row.id} className="staff-kitchen-card">
 <div className="staff-kitchen-toolbar"><h3>#{row.number}</h3><span>{history?(row.status==='cancelled'?'Cancelado':row.status==='rejected'?'Recusado':'Concluído'):row.status==='pending'?'Em análise':row.stage==='ready'?'Pronto':'Em preparo'}</span></div>
 {row.scheduled_release_at&&<p>Preparo liberado em: {new Date(row.scheduled_release_at).toLocaleString('pt-BR')}</p>}
 {history&&<p>{new Date(row.created_at).toLocaleString('pt-BR')}</p>}
 {!history&&row.items.map((item,i)=><div key={i} className="staff-kitchen-item"><strong>{item.quantity} × {item.name}</strong><Modifiers items={item.options}/>{item.notes&&<p>Observação: {item.notes}</p>}</div>)}
 {!history&&row.can_mark_ready===true&&row.stage==='preparing'&&<button disabled={busy} onClick={()=>{if(window.confirm('Confirmar que este pedido está pronto?'))void ready(row)}}>Marcar pronto</button>}
 {reprintAllowed&&row.can_reprint===true&&<button className="secondary" disabled={busy} onClick={()=>{setReprintTarget(row.id);setReprintReason('');setNotice('')}}>Emitir segunda via</button>}
 {reprintAllowed&&reprintTarget===row.id&&row.can_reprint===true&&<form onSubmit={e=>{e.preventDefault();void reprint(row)}}><label>Motivo da segunda via<textarea required minLength={5} maxLength={240} value={reprintReason} onChange={e=>setReprintReason(e.target.value)}/></label><button type="submit" disabled={busy||reprintReason.trim().length<5}>Solicitar impressão</button><button type="button" className="secondary" disabled={busy} onClick={()=>setReprintTarget(null)}>Voltar</button></form>}
 {!history&&acceptAllowed&&row.can_accept===true&&<button disabled={busy} onClick={()=>{if(window.confirm('Aceitar este pedido?'))void ready(row,undefined,'accept')}}>Aceitar pedido</button>}
 {!history&&acceptAllowed&&row.can_reject===true&&<button className="secondary" disabled={busy} onClick={()=>{setRejectTarget(row.id);setRejectReason('')}}>Recusar pedido</button>}
 {!history&&acceptAllowed&&rejectTarget===row.id&&row.can_reject===true&&<form onSubmit={e=>{e.preventDefault();if(!busy&&rejectReason.trim().length>=3&&window.confirm('Confirmar recusa do pedido?')){void ready(row,rejectReason,'reject');setRejectTarget(null)}}}>
 <label>Motivo da recusa<textarea required minLength={3} maxLength={240} value={rejectReason} onChange={e=>setRejectReason(e.target.value)}/></label><button type="submit" disabled={busy||rejectReason.trim().length<3}>Confirmar recusa</button><button type="button" className="secondary" onClick={()=>setRejectTarget(null)}>Voltar</button></form>}
 {!history&&cancelAllowed&&row.can_cancel===true&&<button className="secondary" disabled={busy} onClick={()=>{setCancelTarget(row.id);setCancelReason('')}}>Cancelar pedido</button>}
 {!history&&cancelAllowed&&cancelTarget===row.id&&row.can_cancel===true&&<form onSubmit={e=>{e.preventDefault();if(!busy&&cancelReason.trim().length>=3&&window.confirm('Confirmar cancelamento? Pagamentos já registrados exigem revisão do gestor.')){void ready(row,cancelReason);setCancelTarget(null)}}}>
 <label>Motivo do cancelamento<textarea required minLength={3} maxLength={240} value={cancelReason} onChange={e=>setCancelReason(e.target.value)}/></label>
 <button type="submit" disabled={busy||cancelReason.trim().length<3}>Confirmar cancelamento</button><button type="button" className="secondary" onClick={()=>setCancelTarget(null)}>Voltar</button>
 </form>}
 </article>)}</div>
 </main>
}
