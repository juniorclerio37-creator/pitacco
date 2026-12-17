import {marketplaceOrderName,marketplaceOrderOptions,filterMarketplaceOrders} from './marketplaceOrderIdentity.mjs';
import React,{useEffect,useLayoutEffect,useMemo,useRef,useState} from 'react';
import {Bike, CheckCircle2, ChevronDown, ChefHat, Clock3, ClipboardList, FileText, Plus, Printer, ShoppingBag, TrendingUp, Truck, UserRound, UtensilsCrossed} from 'lucide-react';
import './pedidos.css';
import PartnerDeliveryCard from './PartnerDeliveryCard.jsx';
import {useOwnReturns,OwnReturnCard,OwnReturnDialog} from './OwnReturnBoard.jsx';
import {partitionOwnReturns} from './ownReturnBoard.mjs';
import {mobileStageGroups,mobileSectionExpanded,mobileAttentionSnapshot,mobileNewAttentionStages,reopenMobileStages,tabletAcceptanceMode,tabletMainStageIds} from './mobileStageBoard.mjs';
import {nativeIfoodCancelCandidate} from './partner-delivery-card.mjs';
import {usePartnerDeliveryCards} from './usePartnerDeliveryCards.mjs';
import {useCourierStoreArrivals,ownCourierArrival} from './useCourierStoreArrivals.mjs';
import {useCourierQueueReturns,queueReturnNotice} from './useCourierQueueReturns.mjs';
import {observeWindowsBoardHeight} from './windowsBoardHeight.mjs';
import {scheduleInfo} from './scheduleInfo.mjs';
import {orderDeadline} from './orderDeadline.mjs';
import {businessDay,isDailyOrder} from './dailyOrders.mjs';
import FleetTracking from './FleetTracking.jsx';
import GroupDeliveryDialog from './GroupDeliveryDialog.jsx';
import OrderDetails from './OrderDetails.jsx';
import {deliveryLabel,sourceLabel} from './DeliveryDialog.jsx';
import {shippingReserved} from './IfoodShippingOrder.jsx';
import {receiptItems} from './receiptItems.mjs';
import {orderAddress,publicOrderNumber,validLocalizer} from './orderDisplay.mjs';
const scheduledTime=new Intl.DateTimeFormat('pt-BR',{timeZone:'America/Sao_Paulo',dateStyle:'short',timeStyle:'short'});
const stages=[['scheduled','Agendados'],['analysis','Em análise'],['preparing','Em preparo'],['ready','Pronto'],['delivery','Em entrega'],['completed','Concluído'],['cancelled','Cancelados'],['rejected','Recusados']];
const summary=[['analysis','Em análise',Clock3],['preparing','Em preparo',ChefHat],['ready','Prontos',ShoppingBag],['delivery','Em entrega',Bike],['completed','Concluídos',CheckCircle2]];
const emptyStageIcons={analysis:ClipboardList,preparing:ChefHat,ready:ShoppingBag,delivery:Truck};
function EmptyStage({id}){const Icon=emptyStageIcons[id]||ClipboardList;return <><span className="pedidos-empty-art" aria-hidden="true"><Icon size={50} strokeWidth={1.5}/></span><span>Nenhum pedido nesta etapa</span></>}
const terminal=new Set(['completed','cancelled','rejected']);
const tabletBoardQuery='(min-width: 600px), (min-width: 480px) and (min-height: 700px)';
const tabletLandscapeQuery='(min-width: 900px) and (orientation: landscape)';
function useTabletOrderBoard(enabled,queryText=tabletBoardQuery){
 const [wide,setWide]=useState(()=>enabled&&typeof window!=='undefined'&&window.matchMedia(queryText).matches);
 useEffect(()=>{
  if(!enabled){setWide(false);return;}
  const query=window.matchMedia(queryText);
  const update=()=>setWide(query.matches);
  update();query.addEventListener('change',update);
  return()=>query.removeEventListener('change',update);
 },[enabled,queryText]);
 return enabled&&wide;
}
const brl=n=>Number(n||0).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const ifoodAcceptExpired=order=>order?.source==='ifood'&&Number.isFinite(Date.parse(order?.created_at))&&Date.now()-Date.parse(order.created_at)>=8*60*1000;
const readableModifiers=modifiers=>Array.isArray(modifiers)?modifiers.map(mod=>{
 if(typeof mod==='string')return mod.trim();
 if(!mod||typeof mod!=='object')return '';
 const name=typeof mod.name==='string'?mod.name.trim():'';
 if(!name)return '';
 const quantity=Number(mod.quantity);
 return (Number.isFinite(quantity)&&quantity>0?quantity:1)+' × '+name;
}).filter(Boolean).join(', '):'';

const deliveryType=(order,delivery)=>{
 const mode=delivery?.logistics_provider??order.receipt?.logistics;
 if(mode==='retirada')return {type:'pickup',label:'Retirada na loja'};
 if(mode==='marketplace')return {type:'partner',label:'Entrega via '+(sourceLabel(delivery?.source??order.source)||'parceiro')};
 if(mode==='loja')return {type:'own',label:delivery?.status==='retirada'&&delivery.arrived_at?deliveryLabel(delivery):'Entrega própria'};
 return {type:'unknown',label:'Logística a confirmar'};
};
const canAssign=(order,delivery)=>order.receipt?.logistics!=='retirada'&&order.status==='accepted'&&order.preparation_status==='ready'&&delivery?.logistics_provider==='loja'&&delivery.status==='pendente'&&!delivery.courier_id&&!shippingReserved(delivery);
const isAutomaticDispatch=mode=>mode==='automatico';
const canDispatch=(order,delivery)=>canAssign(order,delivery);
const canConcludeOnWindows=(order,delivery,step)=>(
 order?.source==='proprio' && order?.status==='accepted' &&
 ( (order.receipt?.logistics==='retirada' && step==='ready') ||
   (delivery?.logistics_provider==='loja' && ['ready','delivery'].includes(step)) )
);
const canExecuteConclusion=(order,delivery,step)=>(
 order?.receipt?.logistics==='retirada'?step==='ready':
 step==='delivery'&&delivery?.logistics_provider==='loja'
);
// Identidade de origem local: sem imagens externas ou logotipos com carregamento remoto.
function PlatformIcon({source}){
 const value=String(source||'').toLowerCase();
 const platform=['99food','99','99_food','99-food'].includes(value)?'99food':value==='ifood'?'ifood':value==='keeta'?'keeta':value==='proprio'||value==='loja'||value==='cardapio'?'loja':'outros';
 const labels={ '99food':'99Food',ifood:'iFood',keeta:'Keeta',loja:'Loja',outros:'Outra origem'};
 const mark=platform==='99food'?'99':platform==='ifood'?'iF':platform==='keeta'?'K':<ShoppingBag size={14} aria-hidden="true"/>;
 return <span className="pedidos-platform-icon" data-platform={platform} role="img" aria-label={'Plataforma '+labels[platform]}>{mark}</span>;
}
function cardPayment(order){
 const receipt=order?.receipt||{},status=String(receipt.payment_status||'').toLowerCase();
 const method=String(receipt.payment_method||receipt.payment||'');
 if(receipt.payment==='fiado')return {state:'fiado',label:'Fiado · a receber'};
 if(receipt.payment_confirmed===true||receipt.paid===true||['paid','approved','captured','settled'].includes(status))
  return {state:'paid',label:'Pago'};
 if(receipt.payment_on_delivery===true||receipt.collect_on_delivery===true||/dinheiro|cash|na entrega/i.test(method))
  return {state:'collect',label:'A cobrar'};
 return {state:'review',label:'Pagamento a conferir'};
}
function DeliveryBadge({order,delivery}){
 if(delivery?.status==='entregue' && delivery.completion_without_code_at){
  return <span className="pedidos-delivery-badge" data-delivery="without-code" title="Entrega confirmada pelo entregador sem o código do cliente"><CheckCircle2 size={15} aria-hidden="true"/>Concluído sem código</span>;
 }
 const {type,label}=deliveryType(order,delivery);
 return <span className="pedidos-delivery-badge" data-delivery={type}>{type==='pickup'?<ShoppingBag size={15} aria-hidden="true"/>:<Bike size={15} aria-hidden="true"/>}{label}</span>;
}
export default function Pedidos({client,storeId,orders=[],deliveries=[],couriers=[],badges=[],stage,onAccept,onAccept99Food,onAcceptIfood,onGetIfoodReasons,onRejectIfood,onDecision,onReady,onPickup,onConclude,onDetail,onAssign,onReprint,busy=false,actionError,merchantLayout=false,popupLayout=false,mobileLayout=false,manualPrint=false,onNewOrder,acceptMode='manual',acceptMode99Food='manual',dispatchMode='manual'}){
 const [filter,setFilter]=useState('all'),[search,setSearch]=useState(''),[selected,setSelected]=useState(null),[decision,setDecision]=useState(null);
 const [actingOrder,setActingOrder]=useState(null);
 const [marketplaceAccount,setMarketplaceAccount]=useState('all');
 const marketplaceAccounts=useMemo(()=>marketplaceOrderOptions(orders),[orders]);
 const activeMarketplaceAccount=marketplaceAccounts.some(a=>a.connectionId===marketplaceAccount)?marketplaceAccount:'all';
 useEffect(()=>setMarketplaceAccount('all'),[storeId]);
 const actionLock=useRef(null);
 async function runOrderAction(id,fn){
  if(busy||actionLock.current)return;
  actionLock.current=id;setActingOrder(id);
  try{return await fn();}finally{actionLock.current=null;setActingOrder(null);}
 }
 const [layout,setLayout]=useState('columns');
 const [mobileCollapsed,setMobileCollapsed]=useState({});
 const tabletBoard=useTabletOrderBoard(mobileLayout);
 const tabletWide=useTabletOrderBoard(mobileLayout,tabletLandscapeQuery);
 const [tabletAcceptance,setTabletAcceptance]=useState(null);
 const tabletMode=tabletAcceptance?.storeId===storeId?tabletAcceptance.mode:'unknown';
 const tabletActiveStages=new Set(tabletMainStageIds(tabletMode,tabletWide));
 useEffect(()=>{
  if(!tabletBoard||!client||!storeId)return;
  let stopped=false,running=false;
  async function refresh(){
   if(stopped||running)return;
   running=true;
   try{
    const {data,error}=await client.from('acceptance_settings').select('source,mode,enabled').eq('store_id',storeId);
    if(!stopped)setTabletAcceptance({storeId,mode:error?'unknown':tabletAcceptanceMode(data)});
   }catch{if(!stopped)setTabletAcceptance({storeId,mode:'unknown'});}
   finally{running=false;}
  }
  void refresh();
  const timer=setInterval(refresh,5000);
  const onVisible=()=>{if(document.visibilityState==='visible')void refresh()};
  document.addEventListener('visibilitychange',onVisible);
  return()=>{stopped=true;clearInterval(timer);document.removeEventListener('visibilitychange',onVisible)};
 },[tabletBoard,client,storeId]);
 const [tabletHistory,setTabletHistory]=useState(null);
 const mobileSections=useRef(new Map());
 const attentionRef=useRef({store:null,entries:new Map()});
 useEffect(()=>{setMobileCollapsed({});setTabletHistory(null)},[storeId]);
 useEffect(()=>{if(!tabletBoard)setTabletHistory(null)},[tabletBoard]);
 const jumpToStage=id=>{
  if(tabletBoard){setTabletHistory(tabletActiveStages.has(id)?null:id);return;}
  setMobileCollapsed(prev=>({...prev,[id]:false}));
  mobileSections.current.get(id)?.scrollIntoView({block:'start',inline:'nearest',behavior:'auto'});
 };
 const partnerCards=usePartnerDeliveryCards(client,storeId,orders);
 const courierArrivals=useCourierStoreArrivals(client,storeId);
 const queueReturns=useCourierQueueReturns(client,storeId);
 const {rows:returnRows,refresh:refreshReturns}=useOwnReturns(client,storeId);
 const [returnSelected,setReturnSelected]=useState(null);
 useEffect(()=>{setReturnSelected(null)},[storeId]);
 const returns=useMemo(()=>partitionOwnReturns(returnRows,search),[returnRows,search]);
 const allReturns=useMemo(()=>partitionOwnReturns(returnRows),[returnRows]);
 const selectedReturn=returnRows.find(r=>r.delivery_id===returnSelected);
 const openReturn=r=>{setSelected(null);setDecision(null);setReturnSelected(r.delivery_id)};
 const [groupMode,setGroupMode]=useState(false),[groupIds,setGroupIds]=useState([]),[groupOpen,setGroupOpen]=useState(false),[groupNotice,setGroupNotice]=useState('');
 const clearGroup=()=>{setGroupMode(false);setGroupIds([]);setGroupOpen(false)};
 useEffect(()=>{clearGroup();setGroupNotice('')},[storeId]);
 const [clock,setClock]=useState(Date.now);
 const [day,setDay]=useState(()=>businessDay());
 useEffect(()=>{const timer=setInterval(()=>setDay(businessDay()),5000);return()=>clearInterval(timer)},[]);
 const hasTimedIfood=orders.some(o=>['pending','accepted'].includes(o.status)&&o.preparation_status!=='completed');
 useEffect(()=>{
  if(!hasTimedIfood)return;
  setClock(Date.now());
  const timer=setInterval(()=>setClock(Date.now()),1000);
  return()=>clearInterval(timer);
 },[hasTimedIfood]);
 function acceptRemaining(o){
  if(o.receipt?.provider_scheduled_for||o.scheduled_for)return null;
  const created=Date.parse(o.created_at);
  if(!Number.isFinite(created))return null;
  return Math.max(0,Math.min(480,Math.ceil((created+480000-clock)/1000)));
 }
 function acceptDeadline(o){
  const seconds=acceptRemaining(o);
  if(seconds===null)return null;
  return seconds===0?'Prazo de aceite encerrado':`Prazo de aceite: ${Math.floor(seconds/60)}:${String(seconds%60).padStart(2,'0')}`;
 }
 const badgeByOrder=useMemo(()=>new Map(badges.map(b=>[b.order_id,b])),[badges]);
 const number=o=>publicOrderNumber(o,badgeByOrder.get(o?.id));
 const boardStage=o=>stage(o)==='rejected'?'cancelled':stage(o);
 const dailyOrders=useMemo(()=>orders.filter(o=>!returns.orderIds.has(o.id)&&isDailyOrder(o,stage(o),day)),[orders,stage,day,returns]);
 const counts=useMemo(()=>Object.fromEntries(stages.map(([id])=>[id,dailyOrders.filter(o=>boardStage(o)===id).length+(id==='delivery'?allReturns.active.length:0)])),[dailyOrders,stage,allReturns]);
 useEffect(()=>{
  if(!mobileLayout)return;
  const entries=mobileAttentionSnapshot(dailyOrders,boardStage,allReturns),previous=attentionRef.current;
  attentionRef.current={store:storeId,entries};
  if(previous.store!==storeId)return;
  const changed=mobileNewAttentionStages(previous.entries,entries);
  if(changed.length)setMobileCollapsed(prev=>reopenMobileStages(prev,changed));
 },[mobileLayout,storeId,dailyOrders,stage,allReturns]);
 const filtered=useMemo(()=>filterMarketplaceOrders(dailyOrders,activeMarketplaceAccount).filter(o=>(mobileLayout|| (filter==='all'?(!terminal.has(stage(o))||(!popupLayout&&terminal.has(stage(o))&&['completed','cancelled'].includes(boardStage(o)))):boardStage(o)===filter))&&(!search||[number(o),marketplaceOrderName(o),o.receipt?.customer,o.receipt?.phone,...receiptItems(o.receipt).map(i=>i.name)].join(' ').toLowerCase().includes(search.toLowerCase()))),[dailyOrders,activeMarketplaceAccount,filter,search,stage,popupLayout,mobileLayout,badgeByOrder]);
 const current=orders.find(o=>o.id===selected);
 const closeDetails=()=>{setSelected(null);setDecision(null)};
 const cancelPollId=decision?.status==='99food'&&decision.submitted?decision.id:null;
 useEffect(()=>{
  if(!client||!cancelPollId)return;
  let live=true,running=false;
  const poll=async()=>{if(!live||running)return;running=true;try{
   const {data,error}=await client.rpc('pitacco_99food_cancel_status',{p_order:cancelPollId});
   if(live&&!error&&['queued','claimed','confirmed','review','cancelled_externally'].includes(data?.status))setDecision(p=>p?.id===cancelPollId&&p.status==='99food'?{...p,result:data.status}:p);
  }catch{}finally{running=false;}};
  void poll();const timer=setInterval(poll,3000);return()=>{live=false;clearInterval(timer)};
 },[client,cancelPollId]);
 useEffect(()=>{
  if(decision?.status==='99food'&&current?.id===decision.id&&current.status==='cancelled'){
   setDecision(null);setSelected(null);
  }
 },[current?.id,current?.status,decision?.id,decision?.status]);
 useEffect(()=>{closeDetails()},[storeId]);
 const deliveriesByOrder=useMemo(()=>new Map(deliveries.map(delivery=>[delivery.order_id,delivery])),[deliveries]);
 const [ownDeliveryCodes,setOwnDeliveryCodes]=useState({});
 useEffect(()=>{
  if(!client||!storeId){setOwnDeliveryCodes({});return;}
  let live=true,running=false;
  async function refreshCodes(){
   if(!live||running)return;running=true;
   try{
    const {data,error}=await client.rpc('pitacco_merchant_active_delivery_codes',{p_store:storeId});
    if(!error&&live)setOwnDeliveryCodes(Object.fromEntries((data||[]).map(x=>[x.order_id,x.code])));
   }catch{}finally{running=false}
  }
  setOwnDeliveryCodes({});
  void refreshCodes();
  const interval=setInterval(refreshCodes,12000);
  return()=>{live=false;clearInterval(interval)};
 },[client,storeId]);
 const priorityRank=o=>{const urgent=o.source==='proprio'&&o.receipt?.delivery_service==='priority',late=orderDeadline(o,deliveriesByOrder.get(o.id),stage(o),clock)?.state==='late';return late?(urgent?0:1):urgent?2:orderDeadline(o,deliveriesByOrder.get(o.id),stage(o),clock)?.state==='warning'?3:4};
 const byPriority=(a,b)=>priorityRank(a)-priorityRank(b);
 const lateOrders=dailyOrders.filter(o=>orderDeadline(o,deliveriesByOrder.get(o.id),stage(o),clock)?.state==='late');
 const groupEligible=dailyOrders.filter(o=>stage(o)==='ready'&&canAssign(o,deliveriesByOrder.get(o.id)));
 const groupedOrders=groupEligible.filter(o=>groupIds.includes(o.id));
 const toggleGroup=id=>setGroupIds(ids=>ids.includes(id)?ids.filter(x=>x!==id):[...ids,id]);
 const currentDelivery=deliveriesByOrder.get(current?.id);
 const currentLocalizer=validLocalizer(badgeByOrder.get(current?.id));
 const canDecide=current?.source==='proprio'&&current.status==='pending';
 const canCancelOwnOrder=o=>o?.source==='proprio'&&['analysis','scheduled','preparing','ready','delivery'].includes(stage(o))&&['pending','accepted'].includes(o.status);
 const canCancelOwn=canCancelOwnOrder(current);
 function openOwnCancel(order){if(!canCancelOwnOrder(order))return;setSelected(order.id);setDecision({id:order.id,status:'cancelled',reason:''});}
 const canCancel99Food=o=>o?.source==='99food'&&o.receipt?.provider_sandbox===true&&o.receipt?.is_test===true&&o.receipt?.logistics==='loja'&&['pending','accepted'].includes(o.status)&&['analysis','preparing','ready','delivery'].includes(stage(o));
 async function open99FoodCancel(o){
  if(!canCancel99Food(o))return;
  setSelected(o.id);setDecision({id:o.id,status:'99food',reasonId:'',reason:'',reasons:[],loading:true,error:'',submitted:false});
  try{
   const {data,error}=await client.rpc('pitacco_99food_cancel_reasons',{p_order:o.id});
   if(error)throw error;
   if(!Array.isArray(data)||!data.length)throw Error('Motivos oficiais da 99Food ainda não disponíveis.');
   setDecision(p=>p?.id===o.id&&p.status==='99food'?{...p,reasons:data,loading:false}:p);
  }catch(error){setDecision(p=>p?.id===o.id&&p.status==='99food'?{...p,loading:false,error:error.message||'Não foi possível consultar os motivos.'}:p);}
 }
 const canCancelIfood=current?.source==='ifood'&&['pending','accepted'].includes(current.status)&&['analysis','preparing','ready','delivery'].includes(stage(current));
 const waitingIfood=current?.source==='ifood'&&current.status==='pending';
 const ifoodRequestPending=waitingIfood&&current.receipt?.ifood_manual_accept==='requested';
 const ifoodExpired=waitingIfood&&ifoodAcceptExpired(current);
 const ifoodCancelPending=canCancelIfood&&current.receipt?.ifood_manual_cancel==='requested';
 async function openIfoodReject(order){
  setSelected(order.id);
  setDecision({id:order.id,status:'ifood',reason:'',reasons:[],loading:true,error:''});
  try{
   const reasons=await onGetIfoodReasons(order.id);
   if(!Array.isArray(reasons)||!reasons.length)throw Error('O iFood não disponibilizou motivos de cancelamento para este pedido.');
   setDecision(previous=>previous?.id===order.id&&previous.status==='ifood'?
    {...previous,reasons,loading:false}:previous);
  }catch(error){
   setDecision(previous=>previous?.id===order.id&&previous.status==='ifood'?
    {...previous,error:error.message||'Não foi possível consultar motivos no iFood.',loading:false}:previous);
  }
 }
 const decisionApplies=(canDecide||canCancelOwn)&&decision?.id===current.id&&decision.status!=='ifood';
 const total=orders.filter(o=>isDailyOrder(o,stage(o),day)&&!['cancelled','rejected'].includes(stage(o))).reduce((sum,o)=>sum+Number(o.gross||0),0); 
 // Agrupamento visual por etapa; a classificação continua sendo calculada a
 // partir dos estados confirmados do pedido e da coleta, não por drag-and-drop.
 const boardStages=[['analysis','Em análise'],['preparing','Em preparo'],['ready','Pronto'],['delivery','Em entrega']];
 const historyBoardStages=popupLayout?[]:[['completed','Concluídos'],['cancelled','Cancelados']];
 const auxiliaryStages=[['historical','Outros']];
 const showWindowsBoard=filter==='all';
 const fillWindowsBoard=popupLayout&&!mobileLayout&&showWindowsBoard||tabletBoard&&!tabletHistory;
 const windowsBoardRef=useRef(null);
 // Measure after each render: alerts, wrapping tabs and grouping controls can move the board.
 useLayoutEffect(()=>{if(fillWindowsBoard&&windowsBoardRef.current)return observeWindowsBoardHeight(windowsBoardRef.current);});
 const visibleStages=stages.filter(([key])=>!['rejected','scheduled'].includes(key)&&(popupLayout||['completed','cancelled'].includes(key)));
 if(mobileLayout)visibleStages.splice(4,0,['scheduled','Agendados']);
 const rawBoardGroups=showWindowsBoard?
  [...boardStages,...historyBoardStages,...(mobileLayout?[['scheduled','Agendados']]:[]),...auxiliaryStages.filter(([key])=>filtered.some(o=>stage(o)===key))].map(([id,label])=>({
   id,label,items:filtered.filter(o=>boardStage(o)===id).sort(byPriority)
  })):
  [{id:'all',label:'',items:[...filtered].sort(byPriority)}];

 const boardGroups=mobileLayout?mobileStageGroups(filtered,boardStage,byPriority,returns):rawBoardGroups;
 const displayGroups=tabletBoard?boardGroups.filter(g=>tabletHistory?g.id===tabletHistory:tabletActiveStages.has(g.id)):boardGroups;
 const tabletPendingCount=counts.analysis||0;
 const tabletModeLabel=tabletMode==='automatic'?'Aceite automático ativado':tabletMode==='manual'?'Aceite manual':tabletMode==='mixed'?'Aceite misto':'Aceite não confirmado';
 const tabletShortcuts=boardGroups.filter(g=>!tabletBoard||(!tabletActiveStages.has(g.id)||g.id===tabletHistory)&&!(tabletMode==='automatic'&&g.id==='analysis'&&!tabletPendingCount&&tabletHistory!=='analysis'));
 const waitingReturnCount=allReturns.active.filter(r=>r.state==='at_store').length;
 const returnVisible=mobileLayout||filter==='all'||filter==='delivery';
 const activeReturnCards=returnVisible?returns.active:[];
 return <div className={"pitacco-pedidos windows-cards-only"+(popupLayout?"":" web-compact-orders")+(mobileLayout?" mobile-order-board":"")+(tabletBoard?" mobile-tablet-board":"")} data-order-processing={actingOrder!==null&&busy?"true":undefined} data-layout={!popupLayout&&client&&storeId?layout:"columns"}>
  <header className="pedidos-heading"><div><h2>Pedidos</h2>{mobileLayout?<p className="mobile-order-summary">Acompanhe todas as etapas</p>:<p>Acompanhe e processe os pedidos da sua loja.</p>}</div><span>Pedidos sincronizados com a loja</span>{tabletBoard&&<small className="tablet-acceptance-mode" data-mode={tabletMode}>{tabletModeLabel}</small>}{popupLayout&&onNewOrder&&<button type="button" className="windows-order-create" onClick={onNewOrder}><Plus size={21} aria-hidden="true"/> Novo Pedido</button>}</header>
  {!popupLayout&&client&&storeId&&<nav className="pedidos-layout-switch" aria-label="Visualização dos pedidos">
   <button type="button" className={layout==='columns'?'active':''} aria-pressed={layout==='columns'} onClick={()=>setLayout('columns')}>Colunas</button>
   <button type="button" className={layout==='routes'?'active':''} aria-pressed={layout==='routes'} onClick={()=>setLayout('routes')}>Roteirização</button>
  </nav>}
  {!popupLayout&&client&&storeId&&layout==='routes'&&<FleetTracking client={client} storeId={storeId} onBack={()=>setLayout('columns')}/>}

  {!mobileLayout&&(merchantLayout?<div className="pedidos-kpis">{summary.map(([key,label,Icon])=><button key={key} className={'pedidos-kpi '+(filter===key?'selected':'')} onClick={()=>setFilter(key)}>
   <Icon size={23} aria-hidden="true"/><span><strong>{counts[key]}</strong>{label}</span>
  </button>)}<div className="pedidos-kpi"><TrendingUp size={23} aria-hidden="true"/><span><strong>{brl(total)}</strong>Total registrado*</span></div></div>:
  <div className="pedidos-kpis">{stages.map(([key,label])=><button key={key} className={'pedidos-kpi '+(filter===key?'selected':'')} onClick={()=>setFilter(key)}><strong>{counts[key]}</strong><span>{label}</span></button>)}<div className="pedidos-kpi"><strong>{brl(total)}</strong><span>Total registrado*</span></div></div>)}
  {marketplaceAccounts.length>0&&<label className="marketplace-order-filter"><span>Pedidos por conta</span> <select aria-label="Filtrar pedidos por conta" value={activeMarketplaceAccount} onChange={e=>setMarketplaceAccount(e.target.value)}><option value="all">Todas as contas</option>{marketplaceAccounts.map(a=><option key={a.connectionId} value={a.connectionId}>{a.provider==='ifood'?'iFood':'99Food'} — {a.name}</option>)}</select>{activeMarketplaceAccount!=='all'&&<small> Indicadores, alertas e devoluções continuam gerais.</small>}</label>}
  {mobileLayout&&<div className="mobile-order-search"><label><span>Buscar pedidos</span><input aria-label="Buscar pedido, cliente ou item" placeholder="Nome, telefone ou código" value={search} onChange={e=>setSearch(e.target.value)}/></label></div>}
  {mobileLayout?<><nav className="pedidos-tabs mobile-stage-shortcuts" aria-label={tabletBoard?"Visualização dos pedidos":"Ir para etapa do pedido"}>{tabletBoard&&<button type="button" aria-pressed={!tabletHistory} className={!tabletHistory?'selected':''} onClick={()=>setTabletHistory(null)}>Pedidos</button>}{tabletShortcuts.map(g=><button type="button" key={g.id} aria-pressed={tabletBoard?tabletHistory===g.id:undefined} className={tabletBoard&&tabletHistory===g.id?'selected':''} onClick={()=>jumpToStage(g.id)}>{g.label} ({g.id==='analysis'&&tabletBoard?tabletPendingCount:g.items.length+g.returns.length})</button>)}</nav></>:<div className="pedidos-tabs" aria-label="Filtrar pedidos por situação"><button type="button" aria-pressed={filter==='all'} className={filter==='all'?'selected':''} onClick={()=>setFilter('all')}>{popupLayout?'Em andamento':'Pedidos'}</button>{visibleStages.map(([key,label])=><button type="button" key={key} data-order-filter={key} aria-pressed={filter===key} className={filter===key?'selected':''} onClick={()=>setFilter(key)}>{key==='completed'?'Concluídos':label} ({counts[key]})</button>)}<button type="button" aria-pressed={filter==='returned'} className={filter==='returned'?'selected':''} onClick={()=>setFilter('returned')}>Devoluções ({returns.received.length})</button>{!mobileLayout&&<input aria-label="Buscar pedido, cliente ou item" placeholder="Buscar nome, telefone ou código…" value={search} onChange={e=>setSearch(e.target.value)}/>}</div>}
  {tabletBoard&&tabletMode==='automatic'&&tabletPendingCount>0&&<button type="button" className="tablet-pending-banner" onClick={()=>{setSearch('');setTabletHistory('analysis')}}><strong>{tabletPendingCount} {tabletPendingCount===1?'pedido aguardando':'pedidos aguardando'} análise</strong><span>Conferir pedidos pendentes</span></button>}
  {mobileLayout&&waitingReturnCount>0&&<button type="button" className="mobile-return-banner" onClick={()=>{setSearch('');jumpToStage('delivery')}}><strong>{waitingReturnCount} {waitingReturnCount===1?'devolução aguardando':'devoluções aguardando'} conferência</strong><span>Conferir em Em entrega</span></button>}
  {!!lateOrders.length&&<div className="order-deadline-alert" role="alert"><strong>{lateOrders.length} {lateOrders.length===1?'pedido em atraso':'pedidos em atraso'}</strong> · {lateOrders.map(o=>'#'+number(o)).join(', ')}</div>}
  {groupNotice&&<p role="status" className="notice">{groupNotice}</p>}
  {groupMode&&<div className="group-order-toolbar"><strong>{groupedOrders.length} pedidos selecionados</strong><span>Marque pedidos prontos de entrega própria.</span><button type="button" className="secondary" onClick={clearGroup}>Cancelar</button><button type="button" className="primary" disabled={groupedOrders.length<2||busy} onClick={()=>setGroupOpen(true)}>Selecionar entregador</button></div>}
  {groupOpen&&<GroupDeliveryDialog key={storeId} client={client} storeId={storeId} orders={groupedOrders} deliveryIds={groupedOrders.map(o=>deliveriesByOrder.get(o.id).id)} onClose={()=>setGroupOpen(false)} onSuccess={count=>{clearGroup();setGroupNotice(count+' pedidos agrupados. Aguardando coleta e saída do entregador.')}}/>}
  <div className="pedidos-split"><div ref={fillWindowsBoard?windowsBoardRef:undefined} className={"pedidos-list"+(showWindowsBoard&&!mobileLayout?" pedidos-kanban":mobileLayout?" mobile-order-grid":"")+(fillWindowsBoard?" windows-fill-board":"")+(tabletBoard&&!tabletHistory?" mobile-tablet-active":"")+(tabletBoard&&tabletHistory?" mobile-tablet-history":"")} style={tabletBoard&&!tabletHistory?{'--tablet-columns':tabletActiveStages.size}:undefined} aria-label={showWindowsBoard?(mobileLayout?"Quadro de pedidos":popupLayout?"Quadro de pedidos em andamento":"Quadro de pedidos"):undefined}>
   {!mobileLayout&&!showWindowsBoard&&filtered.length===0&&!activeReturnCards.length&&filter!=='returned'&&<p className="pedidos-list-empty" role="status">{filter==='completed'?'Nenhum pedido concluído encontrado.':filter==='cancelled'?'Nenhum pedido cancelado ou recusado encontrado.':'Nenhum pedido encontrado.'}</p>}
   {displayGroups.map(group=><section className="pedidos-stage-column" data-stage={group.id} key={group.id} ref={mobileLayout?node=>{if(node)mobileSections.current.set(group.id,node);else mobileSections.current.delete(group.id)}:undefined}>
    {mobileLayout&&!tabletBoard&&<button type="button" className="mobile-stage-toggle" aria-expanded={mobileSectionExpanded(mobileCollapsed,group.id)} onClick={()=>setMobileCollapsed(prev=>({...prev,[group.id]:mobileSectionExpanded(prev,group.id)}))}><strong>{group.label}</strong>{group.id==='delivery'&&allReturns.active.length>0&&<small className="mobile-return-warning">{allReturns.active.length} em devolução</small>}<span>{group.items.length+group.returns.length}</span><ChevronDown size={18} aria-hidden="true"/></button>}
    {(!mobileLayout||tabletBoard||mobileSectionExpanded(mobileCollapsed,group.id))&&<>
    {((showWindowsBoard&&!mobileLayout)||tabletBoard)&&<header className="pedidos-stage-title"><strong>{group.label}</strong>{tabletBoard&&group.id==='delivery'&&allReturns.active.length>0&&<small className="mobile-return-warning">{allReturns.active.length} em devolução</small>}<span>{group.items.length+(mobileLayout?group.returns.length:group.id==='delivery'?activeReturnCards.length:0)}</span></header>}
    {(group.id==='ready')&&client&&storeId&&!groupMode&&(!tabletBoard||groupEligible.length>=2)&&<button type="button" className="group-orders-start secondary" disabled={busy||groupEligible.length<2} onClick={()=>{setGroupNotice('');setGroupMode(true);setGroupIds([])}}>{popupLayout&&<Plus size={16} aria-hidden="true"/>}Agrupar pedidos</button>}
    {showWindowsBoard&&group.items.length===0&&!mobileLayout&&!(group.id==='delivery'&&activeReturnCards.length)&&<p className="pedidos-stage-empty">{popupLayout?<EmptyStage id={group.id}/>:"Nenhum pedido nesta etapa"}</p>}
    {mobileLayout?group.returns.map(r=><OwnReturnCard key={r.delivery_id} row={r} onOpen={()=>openReturn(r)}/>):((group.id==='delivery'||group.id==='all')&&returnVisible)&&activeReturnCards.map(r=><OwnReturnCard key={r.delivery_id} row={r} onOpen={()=>openReturn(r)}/>)}
    {mobileLayout&&group.items.length===0&&group.returns.length===0&&<p className={tabletBoard?'pedidos-stage-empty':'mobile-stage-empty'}>{search?'Nenhum resultado nesta etapa':tabletBoard?<EmptyStage id={group.id}/>: 'Nenhum pedido nesta etapa'}</p>}
    {!mobileLayout&&filter==='returned'&&returns.received.map(r=><OwnReturnCard key={r.delivery_id} row={r} onOpen={()=>openReturn(r)}/>)}
    {!mobileLayout&&filter==='returned'&&!returns.received.length&&<p>Nenhuma devolução conferida.</p>}
    {group.items.map(o=>{
   const delivery=deliveriesByOrder.get(o.id);
   const source=sourceLabel(o.source)||o.channel||'Loja';
   const items=receiptItems(o.receipt);
   const firstItem=items[0];
   const deadline=orderDeadline(o,delivery,stage(o),clock);
   const storeArrival=ownCourierArrival(o,delivery,courierArrivals.get(o.id),clock);
   const queueNotice=queueReturnNotice(o,delivery,queueReturns.get(o.id),dispatchMode);
   const arrivedCourier=couriers.find(c=>c.id===delivery?.courier_id)?.name;
   
   return <article key={o.id} aria-label={'Card do pedido '+number(o)} data-source={o.source} data-mobile-stage={mobileLayout?stage(o):undefined}
    data-order-action={actingOrder===o.id?'pending':undefined} aria-busy={actingOrder===o.id} className={'pedidos-card order-card '+(scheduleInfo(o)?'scheduled-order ':'')+(current?.id===o.id?'selected':'')}>
    {storeArrival&&<div className="pedidos-courier-at-store" role="status">
     <span className="pedidos-courier-at-store-title"><Bike size={18} aria-hidden="true"/> ENTREGADOR NA LOJA <i aria-hidden="true"/></span>
     <span className="pedidos-courier-at-store-info"><span>{arrivedCourier||'Entregador'} · Aguardando retirada</span><b aria-label="Tempo de espera">{storeArrival.elapsed}</b></span>
    </div>}
    {queueNotice&&<div className="order-detail-note" role="status"><strong>{queueNotice.title}</strong><p>{queueNotice.detail}</p></div>}
    {groupMode&&stage(o)==='ready'&&canAssign(o,delivery)&&<label className="group-order-checkbox"><input type="checkbox" checked={groupIds.includes(o.id)} onChange={()=>toggleGroup(o.id)}/> Incluir no agrupamento</label>}
    <button type="button" className="pedidos-card-select" aria-haspopup="dialog" aria-expanded={current?.id===o.id} onClick={()=>setSelected(o.id)}>
     <div className="pedidos-compact-content">
      {scheduleInfo(o)&&<span className="scheduled-order-badge"><Clock3 size={13}/> AGENDADO</span>}
      <span className="pedidos-compact-heading">
       <PlatformIcon source={o.source}/><b className="pedidos-compact-number" title={source+' · Pedido #'+number(o)}>#{number(o)}</b>
       <small>{o.created_at?(businessDay(o.created_at)!==day?scheduledTime.format(new Date(o.created_at)):new Date(o.created_at).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit',timeZone:'America/Sao_Paulo'})):''}</small>
       <b className="pedidos-compact-total" title={o.receipt?.provider_merchant_rule_basis_kind?'Base financeira calculada, não é o total pago pelo cliente':undefined}>{brl(o.gross)}</b>
      </span>
      {marketplaceOrderName(o)&&<span className="pedidos-compact-item" title={marketplaceOrderName(o)}><strong>{marketplaceOrderName(o)}</strong></span>}
      <span className="pedidos-compact-customer" title={o.receipt?.customer||'Cliente'}>{popupLayout&&<UserRound size={16} aria-hidden="true"/>}<span>{o.receipt?.customer||'Cliente'}</span></span>
      {firstItem&&<span className="pedidos-compact-item" title={items.map(i=>(i.quantity||1)+' × '+i.name).join(' · ')}>{popupLayout&&<UtensilsCrossed size={15} aria-hidden="true"/>}<span>{firstItem.quantity||1} × {firstItem.name}{items.length>1&&<small> +{items.length-1}</small>}</span></span>}
      {scheduleInfo(o)&&<span className="scheduled-order-info"><strong>{scheduleInfo(o).modality} agendada: {scheduleInfo(o).when}</strong>{o.status==='pending'&&<small>Aceite exclusivamente manual</small>}{o.status==='accepted'&&scheduleInfo(o).waiting&&<small>Pedido aceito · preparo a partir de {scheduleInfo(o).release}</small>}</span>}
      <span className="pedidos-compact-meta">
       {((mobileLayout&&(!tabletBoard||tabletHistory))||!showWindowsBoard||stage(o)==='rejected')&&<span className="store-stage" data-stage={stage(o)}>{stages.find(([id])=>id===stage(o))?.[1]||'Em andamento'}</span>}
       <span className="pedidos-payment-pill" data-payment={cardPayment(o).state}>{popupLayout&&cardPayment(o).state==='paid'&&<CheckCircle2 size={15} aria-hidden="true"/>}{cardPayment(o).label}</span>
       <DeliveryBadge order={o} delivery={delivery}/>
       {ownDeliveryCodes[o.id]&&<span className="pedidos-own-delivery-code" title="Código disponível apenas ao gestor desta loja">Código da entrega: <strong>{ownDeliveryCodes[o.id]}</strong></span>}
       {delivery?.completion_without_code_at&&<span className="pedidos-no-code-time" title="Concluído sem validação do PIN">Confirmado em {new Date(delivery.completion_without_code_at).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo',day:'2-digit',month:'2-digit',hour:'2-digit',minute:'2-digit'})}{couriers.find(c=>c.id===delivery.courier_id)?.name?' · '+couriers.find(c=>c.id===delivery.courier_id).name:''}</span>}
      </span>
      {o.source==='proprio'&&o.receipt?.delivery_service==='priority'&&<span className="order-priority-label">⚡ Entrega prioritária</span>}
      {deadline&&<span className="order-deadline" data-state={deadline.state}><Clock3 size={13} aria-hidden="true"/><span>{deadline.label}</span><b>{deadline.text}</b></span>}
      {validLocalizer(badgeByOrder.get(o.id))&&<span className="pedidos-localizer" aria-label="Localizador de ligação do pedido"><strong>LOCALIZADOR</strong><b>{validLocalizer(badgeByOrder.get(o.id))}</b></span>}
     </div>
    </button>
    {partnerCards.has(o.id)&&<PartnerDeliveryCard snapshot={partnerCards.get(o.id)}/>}
    {nativeIfoodCancelCandidate(o,delivery)&&typeof onDetail==='function'&&<button type="button" className="secondary pdc-cancel" disabled={busy} onClick={()=>onDetail(o)}>Cancelar solicitação de entregador iFood</button>}
    {o.source==='proprio'&&o.status==='pending'&&stage(o)==='analysis'&&<div className="pedidos-card-actions">
     {<button type="button" className="secondary pedidos-reject-button" disabled={busy} onClick={()=>{setSelected(o.id);setDecision({id:o.id,status:'rejected',reason:''})}}>Recusar</button>}
     <button type="button" className="primary pedidos-step-button" disabled={busy} onClick={()=>runOrderAction(o.id,()=>onAccept(o.id))}>Aceitar</button>
     {canCancelOwnOrder(o)&&<button type="button" className="secondary pedidos-card-cancel" disabled={busy||!onDecision} onClick={()=>openOwnCancel(o)}>Cancelar</button>}
    </div>}
    {o.source==='99food'&&o.status==='pending'&&o.receipt?.provider_sandbox===true&&o.receipt?.is_test===true&&<div className="pedidos-card-actions"><button type="button" className="primary pedidos-step-button" disabled={busy||!onAccept99Food||acceptMode99Food==='automatic'} onClick={()=>runOrderAction(o.id,()=>onAccept99Food?.(o.id))}>Aceitar</button>{acceptMode99Food==='automatic'&&<span role="status">Aceite automático ativo · aguardando 99Food</span>}</div>}
    {o.status==='pending'&&canCancel99Food(o)&&<div className="pedidos-card-actions"><button type="button" className="secondary pedidos-card-cancel" disabled={busy||!client} onClick={()=>open99FoodCancel(o)}>Cancelar</button></div>}
    {o.source==='ifood'&&o.status==='pending'&&<div className="pedidos-card-actions">
     <button type="button" className="primary" disabled={busy||o.status!=='pending'||(acceptMode==='automatic'&&!scheduleInfo(o))||!onAcceptIfood||ifoodAcceptExpired(o)||o.receipt?.ifood_manual_accept==='requested'||o.receipt?.ifood_manual_cancel==='requested'} onClick={()=>runOrderAction(o.id,()=>onAcceptIfood?.(o.id))}>Aceitar</button>
     <button type="button" className="secondary pedidos-reject-button" disabled={busy||o.status!=='pending'||!onRejectIfood||!onGetIfoodReasons||o.receipt?.ifood_manual_accept==='requested'||o.receipt?.ifood_manual_cancel==='requested'} onClick={()=>void openIfoodReject(o)}>Recusar</button>
     {o.status==='pending'&&acceptMode==='automatic'&&!scheduleInfo(o)&&<span role="status">Aceite automático ativo · aguardando iFood</span>}
     {acceptRemaining(o)!==null&&<span role="status" className={(acceptRemaining(o)<=120?'notice error ':'')+'pedidos-accept-deadline'} title={acceptDeadline(o)}>{acceptRemaining(o)>0?Math.floor(acceptRemaining(o)/60)+':'+String(acceptRemaining(o)%60).padStart(2,'0'):acceptDeadline(o)}</span>}
     {o.receipt?.ifood_manual_accept==='requested'&&<span role="status">Aguardando confirmação do iFood</span>}
     {o.receipt?.ifood_manual_cancel==='requested'&&<span role="status">Cancelamento solicitado ao iFood</span>}
    </div>}
    {o.status==='pending'&&stage(o)!=='analysis'&&canCancelOwnOrder(o)&&<div className="pedidos-card-actions"><button type="button" className="secondary pedidos-card-cancel" disabled={busy||!onDecision} onClick={()=>openOwnCancel(o)}>Cancelar</button></div>}
    {o.status==='accepted'&&!terminal.has(stage(o))&&<div className="pedidos-card-actions">
     {canCancelOwnOrder(o)&&<button type="button" className="secondary pedidos-card-cancel" disabled={busy||!onDecision} onClick={()=>openOwnCancel(o)}>Cancelar</button>}
     {canCancel99Food(o)&&<button type="button" className="secondary pedidos-card-cancel" disabled={busy||!client} onClick={()=>open99FoodCancel(o)}>Cancelar</button>}
     {o.source==='ifood'&&['preparing','ready','delivery'].includes(stage(o))&&
      (o.receipt?.ifood_manual_cancel==='requested'?<span role="status">Cancelamento solicitado ao iFood</span>:
       <button type="button" className="secondary pedidos-card-cancel" title="Cancelar pedido no iFood" aria-label="Cancelar pedido no iFood" disabled={busy||!onRejectIfood||!onGetIfoodReasons} onClick={()=>void openIfoodReject(o)}>Cancelar</button>)}
     {stage(o)==='preparing'&&<button type="button" className="primary pedidos-step-button" disabled={busy} onClick={()=>runOrderAction(o.id,()=>onReady(o.id))}>Marcar pronto</button>}
     {stage(o)==='ready'&&o.source==='proprio'&&o.receipt?.logistics==='retirada'&&<span role="status" className="pickup-ready-note">Disponível para retirada</span>}
     {stage(o)==='ready'&&o.source==='proprio'&&o.receipt?.logistics==='retirada'&&<button type="button" className="primary pedidos-step-button pedidos-pickup-finish" disabled={busy||!onPickup} onClick={()=>runOrderAction(o.id,()=>onPickup?.(o.id))}>Finalizar</button>}
     {stage(o)==='ready'&&canDispatch(o,delivery,dispatchMode)&&<button type="button" className="primary pedidos-step-button" title="Despachar entrega: selecionar entregador ou consultar parceiros" disabled={busy} onClick={()=>onAssign(o)}><Bike size={16} aria-hidden="true"/> Selecionar entregador</button>}
     {stage(o)==='ready'&&delivery&&(delivery.courier_id||shippingReserved(delivery)||(o.source==='ifood'&&o.receipt?.ifood_test===true&&o.receipt?.ifood_shipping_state==='allocated'))&&<button type="button" className="secondary pedidos-step-button" disabled={busy} onClick={()=>onDetail(o)}>Gerenciar entrega</button>}
     {stage(o)==='ready'&&canAssign(o,delivery)&&isAutomaticDispatch(dispatchMode)&&!delivery.manual_dispatch_hold&&<span role="status">Atribuição automática ativa · seleção manual também disponível</span>}
     {stage(o)==='ready'&&delivery?.courier_id&&!storeArrival&&<span role="status">Entregador selecionado · aguardando saída</span>}
     {stage(o)==='ready'&&delivery?.logistics_provider==='marketplace'&&<span className="pedidos-partner-wait" role="status">{popupLayout&&<Truck size={17} aria-hidden="true"/>}Aguardando coleta pelo parceiro</span>}
     
     {stage(o)==='delivery'&&<button type="button" className="secondary pedidos-step-button pedidos-track-button" disabled={busy} onClick={()=>onDetail(o)}>Acompanhar entrega</button>}
     {o.source==='ifood'&&delivery?.logistics_provider==='loja'&&
      (o.receipt?.ifood_status==='DISPATCHED'?<span role="status">Despacho confirmado pelo iFood</span>:
       delivery.status==='retirada'?<span role="status">Saída registrada · aguardando DISPATCHED do iFood. Confira a sincronização no app do entregador.</span>:
       stage(o)==='ready'&&delivery.courier_id?<span role="status">O entregador deve coletar e tocar em Sair para entrega para despachar no iFood.</span>:null)}
     {o.receipt?.logistics!=='retirada'&&canConcludeOnWindows(o,delivery,stage(o))&&<button
       type="button" className="secondary pedidos-complete-button"
       disabled={busy||!canExecuteConclusion(o,delivery,stage(o))||
         !(o.receipt?.logistics==='retirada'?onPickup:onConclude)}
       title={canExecuteConclusion(o,delivery,stage(o))?
         (o.receipt?.logistics==='retirada'?'Registrar retirada concluída':'Concluir somente após chegada e comprovação da entrega'):
         'Aguarde a saída e a comprovação da entrega antes de concluir'}
       onClick={()=>onConclude?.(o.id)}>
       <CheckCircle2 size={16} aria-hidden="true"/> Concluir
      </button>}
     {popupLayout&&<button type="button" className="secondary pedidos-card-details" aria-label={'Detalhes do pedido '+number(o)} onClick={()=>setSelected(o.id)}><FileText size={16} aria-hidden="true"/> Detalhes</button>}
     <button type="button" className="secondary pedidos-card-print" aria-label={(manualPrint?"Imprimir no navegador pedido ":"Reimprimir comanda do pedido ")+number(o)} disabled={busy} onClick={()=>runOrderAction(o.id,()=>onReprint(o.id))}><Printer size={16} aria-hidden="true"/></button>
    </div>}
    {stage(o)==='completed'&&o.status==='accepted'&&<div className="pedidos-card-actions"><button type="button" className="secondary pedidos-card-print" aria-label={'Reimprimir pedido '+number(o)} disabled={busy||!onReprint} onClick={()=>runOrderAction(o.id,()=>onReprint(o.id))}><Printer size={16} aria-hidden="true"/></button></div>}
   </article>;
  })}</>}</section>)}</div>
  </div>
  {selectedReturn&&<OwnReturnDialog key={selectedReturn.delivery_id} row={selectedReturn} client={client} onClose={()=>setReturnSelected(null)} onSaved={async()=>{await refreshReturns();setReturnSelected(null)}}/>}
  {current&&!returns.orderIds.has(current.id)&&<OrderDetails key={current.id} order={current} delivery={currentDelivery} number={number(current)}
   stage={stage(current)} stageLabel={stages.find(([id])=>id===stage(current))?.[1]||'Em andamento'}
   platform={<PlatformIcon source={current.source}/>} origin={[sourceLabel(current.source)||current.channel||'Loja',marketplaceOrderName(current)].filter(Boolean).join(' · ')}
   localizer={currentLocalizer} items={receiptItems(current.receipt)} modifiers={readableModifiers}
   deliveryBadge={<DeliveryBadge order={current} delivery={currentDelivery}/>}
   courierName={couriers.find(courier=>courier.id===currentDelivery?.courier_id)?.name}
   onClose={closeDetails} actionError={actionError}
   decisionOpen={decision?.id===current.id} actions={<>
{(current.source==='keeta'||(current.source==='99food'&&!canCancel99Food(current)))&&!terminal.has(stage(current))&&<p className="order-detail-note">Para cancelar, use o painel oficial da plataforma. O Pitacco não possui cancelamento integrado confirmado para esta origem.</p>}{(currentDelivery||current.receipt?.logistics!=='retirada')&&<button className="secondary" onClick={()=>onDetail(current)}>Entrega e entregador</button>}
{current.status==='accepted'&&<button className="secondary" disabled={busy} onClick={()=>onReprint(current.id)}>🖨️ {manualPrint?'Imprimir no navegador':'Reimprimir'}</button>}
{current.source==='99food'&&current.status==='pending'&&current.receipt?.provider_sandbox===true&&current.receipt?.is_test===true&&<>{acceptMode99Food==='automatic'?<p role="status">Aceite automático ativo · aguardando 99Food</p>:<button className="primary" disabled={busy||!onAccept99Food} onClick={()=>onAccept99Food?.(current.id)}>Aceitar pedido na 99Food</button>}</>}
{stage(current)==='preparing'&&current.status==='accepted'&&<button className="primary" disabled={busy} onClick={()=>onReady(current.id)}>Marcar pronto</button>}
{stage(current)==='ready'&&current.source==='proprio'&&current.receipt?.logistics==='retirada'&&<button className="primary" disabled={busy||!onPickup} onClick={()=>onPickup?.(current.id)}>Finalizar</button>}
{stage(current)==='ready'&&canDispatch(current,currentDelivery,dispatchMode)&&<button className="primary" disabled={busy} onClick={()=>onAssign(current)}>Selecionar entregador</button>}
{stage(current)==='delivery'&&current.source==='proprio'&&<button className="primary" disabled={busy||!onConclude} onClick={()=>onConclude?.(current.id)}>Concluir entrega</button>}
{canDecide&&<>
 <button className="primary" disabled={busy} onClick={()=>onAccept(current.id)}>{scheduleInfo(current)?'Aceitar pedido':'Aceitar e iniciar preparo'}</button>
 <button type="button" className="secondary" disabled={busy} onClick={()=>setDecision({id:current.id,status:'rejected',reason:''})}>Recusar pedido</button>
 </>}{canCancel99Food(current)&&<button type="button" className="secondary" disabled={busy||!client} onClick={()=>open99FoodCancel(current)}>Cancelar</button>}{canCancelOwn&&<button type="button" className="secondary" disabled={busy||!onDecision} onClick={()=>openOwnCancel(current)}>Cancelar</button>}{waitingIfood&&!ifoodRequestPending&&!ifoodCancelPending&&(acceptMode!=='automatic'||scheduleInfo(current))&&<>
 { !ifoodExpired&&<button className="primary" disabled={busy||!onAcceptIfood} onClick={()=>onAcceptIfood?.(current.id)}>Aceitar pedido no iFood</button>}
 </>}{canCancelIfood&&!ifoodRequestPending&&!ifoodCancelPending&&<button type="button" className="secondary" disabled={busy||!onRejectIfood||!onGetIfoodReasons} aria-label="Cancelar pedido no iFood" onClick={()=>void openIfoodReject(current)}>Cancelar</button>}
  </>}>
{stage(current)==='ready'&&current.source==='proprio'&&current.receipt?.logistics==='retirada'&&<p role="status" className="order-detail-note">Disponível para retirada. Clique em Finalizar somente após entregar o pedido ao cliente.</p>}
{stage(current)==='ready'&&currentDelivery?.courier_id&&<p role="status" className="order-detail-note">Entregador atribuído · aguardando saída</p>}
{stage(current)==='ready'&&currentDelivery?.logistics_provider==='marketplace'&&<p role="status" className="order-detail-note">Aguardando retirada pelo parceiro</p>}
{current.source==='ifood'&&currentDelivery?.logistics_provider==='loja'&&current.status==='accepted'&&current.receipt?.ifood_status!=='DISPATCHED'&&['ready','delivery'].includes(stage(current))&&<p role="status" className="order-detail-note">O despacho só é confirmado quando o iFood enviar DISPATCHED. No aplicativo do entregador, registre a coleta e toque em Sair para entrega. Se a saída já foi registrada, confira Sincronizar despacho com iFood.</p>}
{stage(current)==='delivery'&&<p role="status" className="order-detail-note">A conclusão exige chegada e comprovação registradas pelo entregador; pedidos de marketplaces aguardam a confirmação oficial.</p>}
{queueReturnNotice(current,currentDelivery,queueReturns.get(current.id),dispatchMode)&&<p role="status" className="order-detail-note">Devolvido à fila pelo entregador · {queueReturnNotice(current,currentDelivery,queueReturns.get(current.id),dispatchMode).detail}</p>}
{canAssign(current,currentDelivery)&&isAutomaticDispatch(dispatchMode)&&!currentDelivery.manual_dispatch_hold&&<p role="status" className="order-detail-note">Atribuição automática ativa · você pode selecionar manualmente</p>}
{current.status==='accepted'&&scheduleInfo(current)?.waiting&&<p className="order-detail-note">Agendamento aceito. Preparo liberado a partir de {scheduleInfo(current).release}.</p>}
{(waitingIfood||ifoodCancelPending||current.receipt?.ifood_manual_cancel==='failed')&&<div role="status" className="order-detail-meta">
 {ifoodCancelPending?<p>Cancelamento solicitado ao iFood. Aguardando confirmação oficial.</p>:
 ifoodRequestPending?<p>Aguardando confirmação oficial do iFood. Não aceite novamente.</p>:
 acceptMode==='automatic'&&!scheduleInfo(current)?<p>Aceite automático ativo. Aguardando o iFood.</p>:
 ifoodExpired?<p>Prazo de aceite do iFood encerrado.</p>:null}
 {current.receipt?.ifood_manual_accept==='failed'&&<p>O envio anterior falhou. Tente novamente se o prazo ainda estiver aberto.</p>}
 {current.receipt?.ifood_manual_cancel==='failed'&&<p>O iFood não confirmou o cancelamento anterior. Consulte o motivo e tente novamente se permitido.</p>}
</div>}{decision?.id===current.id&&decision.status==='ifood'&&<form className="order-detail-decision" tabIndex={-1} onSubmit={async e=>{
 e.preventDefault();if(!decision.reason)return;
 const completed=await onRejectIfood(current.id,decision.reason);if(completed)setDecision(null);
 }}>
 <h4>Cancelar pedido no iFood</h4>
 <p>O pedido só será marcado como cancelado quando o iFood confirmar o cancelamento.</p>
 {decision.loading?<p>Consultando motivos disponíveis no iFood…</p>:
 decision.error?<p role="alert">{decision.error}</p>:
 <label>Motivo do cancelamento
 <select required value={decision.reason} onChange={event=>setDecision({...decision,reason:event.target.value})}>
 <option value="">Selecione o motivo</option>
 {decision.reasons.map(reason=><option key={reason.code} value={reason.code}>{reason.description}</option>)}
 </select>
 </label>}
 <button className="primary" disabled={busy||decision.loading||!decision.reason||Boolean(decision.error)}>Solicitar cancelamento no iFood</button>
 <button type="button" className="secondary" disabled={busy} onClick={()=>setDecision(null)}>Voltar</button>
 </form>}{decision?.id===current.id&&decision.status==='99food'&&<form className="order-detail-decision" tabIndex={-1} onSubmit={async e=>{
 e.preventDefault();const chosen=decision.reasons.find(r=>String(r.id)===decision.reasonId);if(decision.loading||decision.submitted||!chosen||(chosen.requires_description&&!decision.reason.trim()))return;
 const id=current.id;
 setDecision(previous=>previous?.id===id?{...previous,loading:true,error:''}:previous);
 try{
  const {data,error}=await client.rpc('pitacco_99food_request_cancel',{p_order:id,p_reason_id:Number(decision.reasonId),p_reason:decision.reason.trim()||null});
  if(error)throw error;
  if(!['queued','claimed','confirmed','review','cancelled_externally'].includes(data?.status))throw Error('Solicitação não confirmada.');
  setDecision(previous=>previous?.id===id&&previous.status==='99food'?{...previous,loading:false,submitted:true,error:'',result:data.status}:previous);
 }catch(error){setDecision(previous=>previous?.id===id&&previous.status==='99food'?{...previous,loading:false,error:error.message||'Não foi possível solicitar o cancelamento.'}:previous);}
 }}>
 <h4>Cancelar pedido na 99Food</h4>
 <p>O pedido só será cancelado no Pitacco após confirmação oficial da 99Food.</p>
 {decision.submitted?<p role="status">{decision.result==='review'?'Solicitação precisa de conferência. Não reenvie.':['confirmed','cancelled_externally'].includes(decision.result)?'Cancelamento confirmado pela 99Food.':'Solicitação registrada. Aguardando confirmação oficial.'}</p>:<>
 {decision.loading?<p>Consultando motivos da 99Food…</p>:<label>Motivo do cancelamento<select required value={decision.reasonId} disabled={!decision.reasons.length} onChange={e=>setDecision({...decision,reasonId:e.target.value,reason:''})}><option value="">Selecione o motivo</option>{decision.reasons.map(r=><option key={r.id} value={String(r.id)}>{r.label}</option>)}</select></label>}
 {decision.reasonId&&<label>{decision.reasons.find(r=>String(r.id)===decision.reasonId)?.requires_description?'Descreva o motivo (obrigatório)':'Informações adicionais (opcional)'}<input required={Boolean(decision.reasons.find(r=>String(r.id)===decision.reasonId)?.requires_description)} maxLength={200} disabled={decision.loading} value={decision.reason} onChange={e=>setDecision({...decision,reason:e.target.value})}/></label>}
 {decision.error&&<p role="alert">{decision.error}</p>}
 <button className="primary" disabled={busy||decision.loading||!decision.reasons.some(r=>String(r.id)===decision.reasonId&&(!r.requires_description||decision.reason.trim()))}>Solicitar cancelamento na 99Food</button>
 </>}
 <button type="button" className="secondary" disabled={decision.loading} onClick={()=>setDecision(null)}>{decision.submitted?'Fechar':'Voltar'}</button>
 </form>}{decisionApplies&&<form className="order-detail-decision" tabIndex={-1} onSubmit={async event=>{
 event.preventDefault();
 const ok=await onDecision(current.id,decision.status,decision.reason);if(ok)setDecision(null);
 }}>
 {decision.status==='cancelled'&&<><h4>Cancelar pedido da loja</h4><p>O pedido será cancelado no Pitacco. {current.receipt?.logistics==='retirada'?'A retirada será cancelada.':'A entrega própria será encerrada.'} Nenhuma solicitação de cancelamento será enviada ao iFood. {current.receipt?.mp_payment_id&&current.receipt?.payment_status==='paid'?'Se a loja estiver habilitada para a devolução automática, este cancelamento também solicitará a devolução integral do Pix. Acompanhe a confirmação do Mercado Pago em Configurações.':'Confira pagamentos e eventuais estornos separadamente.'} Alimentos preparados não retornam ao estoque.</p></>}
 <label>Motivo {decision.status==='rejected'?'da recusa':'do cancelamento'}
 <input required minLength={3} maxLength={240} value={decision.reason} onChange={event=>setDecision({...decision,reason:event.target.value})}/>
 </label>
 <button disabled={busy||decision.reason.trim().length<3}>{decision.status==='rejected'?'Confirmar recusa':'Confirmar cancelamento'}</button>
 <button type="button" disabled={busy} className="secondary" onClick={()=>setDecision(null)}>Voltar</button>
 </form>}
  </OrderDetails>}
 </div>
}
