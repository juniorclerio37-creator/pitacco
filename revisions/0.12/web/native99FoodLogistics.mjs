// The native marketplace delivery is not a new Delivery Hub request.
// Fail closed for conflicting or missing production 99Food logistics.
export function native99FoodLogistics(order){
 const r=order?.receipt;
 if(order?.source!=='99food'||r?.environment!=='production'||r?.provider_sandbox!==false||r?.is_test!==false||r?.test!==false)return null;
 return ['loja','marketplace','retirada'].includes(r.logistics)?r.logistics:'unknown';
}
export function allowOwnAssignment(order,delivery){
 const mode=native99FoodLogistics(order);
 return (mode===null||mode==='loja')&&delivery?.logistics_provider==='loja';
}
export function native99FoodBadge(order){
 const mode=native99FoodLogistics(order);
 if(mode==='marketplace')return {type:'partner',label:'Entrega via 99Food'};
 if(mode==='retirada')return {type:'pickup',label:'Retirada na loja'};
 if(mode==='unknown')return {type:'unknown',label:'Logística a confirmar'};
 return null;
}

const partnerLabels=Object.freeze({
 courier_on_way:'Entregador 99Food a caminho',
 courier_arrived:'Entregador 99Food na loja',
 in_delivery:'Em entrega pela 99Food',
 customer_arrived:'Entregador chegou ao cliente',
 checking:'99Food verificando a entrega',
 attention:'Entrega 99Food a conferir',
 reassigning:'99Food buscando outro entregador',
 delivered:'Entrega confirmada pela 99Food'
});
export function partnerStatusLabel(order,snapshot){
 if(native99FoodLogistics(order)!=='marketplace'||!snapshot||snapshot.order_id!==order.id)return null;
 const status=snapshot.provider_order_status;
 if(snapshot.state==='delivered'&&status!==600)return null;
 if(status===600&&snapshot.state!=='delivered')return null;
 if(![100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981].includes(status))return null;
 if(![100,200,400,500,600].includes(status)&&snapshot.state!=='attention')return null;
 return Object.hasOwn(partnerLabels,snapshot.state)?partnerLabels[snapshot.state]:null;
}
export function scopedPartnerSnapshots(rows,ids){
 const allowed=new Set(ids),out=Object.create(null),conflicts=new Set();
 for(const row of Array.isArray(rows)?rows:[]){
  if(!row||!allowed.has(row.order_id)||conflicts.has(row.order_id))continue;
  if(Object.hasOwn(out,row.order_id)){delete out[row.order_id];conflicts.add(row.order_id);continue;}
  out[row.order_id]=row;
 }
 return out;
}

 // Only the authenticated, store-scoped native snapshot can advance the board.
 // Provider order status 400 alone is NOT proof of physical collection.
export function native99FoodBoardStage(order,baseStage,snapshot){
 if(!['preparing','ready','delivery'].includes(baseStage)||order?.status!=='accepted'||!partnerStatusLabel(order,snapshot))return baseStage;
 if(snapshot.state==='delivered'&&snapshot.provider_order_status===600)return 'completed';
 if(![100,200,400,500].includes(snapshot.provider_order_status))return baseStage;
 if((snapshot.state==='in_delivery'&&snapshot.provider_delivery_status===140)||
    (snapshot.state==='customer_arrived'&&snapshot.provider_delivery_status===150)||
    (snapshot.state==='checking'&&snapshot.provider_delivery_status===160))return 'delivery';
 return baseStage;
}

export function native99FoodRider(order,snapshot){
 if(!partnerStatusLabel(order,snapshot)||!['pending','accepted'].includes(order.status)||order.preparation_status==='completed'||!['courier_on_way','courier_arrived','in_delivery','customer_arrived','checking'].includes(snapshot.state)||![100,200,400,500].includes(snapshot.provider_order_status))return null;
 const name=typeof snapshot.rider_name==='string'?snapshot.rider_name.trim():'';
 const phone=typeof snapshot.rider_phone==='string'&&/^\+?[0-9]{8,15}$/.test(snapshot.rider_phone)?snapshot.rider_phone:'';
 return name||phone?{name:name.slice(0,160),phone}:null;
}

// Preparation and physical delivery are independent. The provider action still
// requires server authorization and a fresh official status read by the worker.
export function canMarkOrderReady(order,stage,productionAllowed=false){
 if(order?.status!=='accepted')return false;
 if(order.source!=='99food'||order.receipt?.environment!=='production')return stage==='preparing';
 return Boolean(productionAllowed&&native99FoodLogistics(order)&&
  order.preparation_status==='preparing'&&order.receipt.provider_status===200&&
  ['preparing','delivery'].includes(stage));
}

export async function fetchProduction99Capabilities(client,storeId,ids){
 const allowed=new Set();
 const requested=[...new Set(ids)];
 for(let i=0;i<requested.length;i+=100){
  const batch=requested.slice(i,i+100),scope=new Set(batch);
  try{
   const {data,error}=await client.rpc('pitacco_99food_production_capabilities',{p_store:storeId,p_orders:batch});
   if(!error&&Array.isArray(data))for(const id of data)if(scope.has(id))allowed.add(id);
  }catch{/* Failed batches grant no permissions; the next refresh rechecks. */}
 }
 return [...allowed];
}
