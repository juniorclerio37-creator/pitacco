// Pure pickup action planner for #399. The server must independently enforce authorization,
// exact membership, arrival/collection/departure and the return-to-queue guards.
// This is not a provider API or a substitute for a verified server snapshot.
export function pickupStage(d) {
 if(!d?.id||!d.store_id||!d.courier_id||d.logistics_provider!=="loja"||d.capacity_released_at||!["atribuida","aceita"].includes(d.status))return null;
 if(["SHIPPING_REQUESTING","SHIPPING_SUBMITTED","SHIPPING_UNCERTAIN"].includes(d.external_delivery_status))return null;
 if(d.collected_at)return d.status==="aceita"?"depart":null;
 return d.store_arrived_at?"collect":"store_arrive";
}

export function pickupGroups(deliveries) {
 const groups=new Map();
 for(const d of Array.isArray(deliveries)?deliveries:[]){
  const stage=pickupStage(d);
  if(!stage)continue;
  const key=JSON.stringify([d.store_id,d.courier_id]);
  if(!groups.has(key))groups.set(key,{storeId:d.store_id,courierId:d.courier_id,rows:new Map()});
  groups.get(key).rows.set(d.id,d);
 }
 return [...groups.values()].map(({storeId,courierId,rows})=>{
  const deliveries=[...rows.values()].sort((a,b)=>String(a.id).localeCompare(String(b.id)));
  const stage=["store_arrive","collect","depart"].find(s=>deliveries.some(d=>pickupStage(d)===s));
  const targets=deliveries.filter(d=>pickupStage(d)===stage);
  return {storeId,courierId,stage,deliveryIds:targets.map(d=>d.id),snapshot:JSON.stringify(deliveries.map(d=>[d.id,d.batch_id??null,d.status,d.store_arrived_at??null,d.collected_at??null])),deliveries};
 });
}

export function canReturnToQueue(delivery,deliveries) {
 if(pickupStage(delivery)!=="store_arrive")return false;
 return !delivery.batch_id||!(Array.isArray(deliveries)?deliveries:[]).some(d=>d.id!==delivery.id&&d.store_id===delivery.store_id&&d.courier_id===delivery.courier_id&&d.batch_id===delivery.batch_id&&["atribuida","aceita"].includes(d.status)&&(d.store_arrived_at||d.collected_at));
}

export function pickupPlanStillCurrent(plan,deliveries) {
 if(!plan)return false;
 return pickupGroups(deliveries).some(g=>g.storeId===plan.storeId&&g.courierId===plan.courierId&&g.stage===plan.stage&&g.snapshot===plan.snapshot);
}

export function pickupDepartureUnits(plan){
 if(plan?.stage!=="depart"||!plan.deliveries.length||plan.deliveries.some(d=>pickupStage(d)!=="depart"))return [];
 const units=new Map();
 for(const d of plan.deliveries){
  const key=d.batch_id?"batch:"+d.batch_id:"single:"+d.id;
  if(!units.has(key))units.set(key,{batchId:d.batch_id??null,deliveryIds:[]});
  units.get(key).deliveryIds.push(d.id);
 }
 return [...units.values()];
}
