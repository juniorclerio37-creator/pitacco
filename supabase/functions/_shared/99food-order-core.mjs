const MAX_ID=9223372036854775807n;
const fail=code=>{throw new Error(code)};
function object(v){return v!==null&&typeof v==='object'&&!Array.isArray(v);}
export function exactId(v){
 if(typeof v==='number'&&!Number.isSafeInteger(v))fail('id_precision');
 if(!['string','number','bigint'].includes(typeof v))fail('invalid_id');
 const s=String(v);
 if(!/^[1-9]\d{0,18}$/.test(s)||BigInt(s)>MAX_ID)fail('invalid_id');
 return s;
}
function appShop(v){if(typeof v!=='string'||!v||v.length>255)fail('invalid_app_shop');return v;}
function integer(v){if(typeof v!=='number'&&typeof v!=='string'&&typeof v!=='bigint')fail('invalid_integer');if(!/^\d{1,6}$/.test(String(v)))fail('invalid_integer');return Number(v);}
const cancelled=new Set([901,902,903,921,922,923,941,942,943,944,945,946,961,971,981]);
const states=new Map([[100,'new'],[200,'accepted'],[400,'in_transit'],[500,'arrived'],[600,'completed']]);
function scopedField(d,o,k){
 const a=d[k],b=o?.[k];
 if(a!==undefined&&a!==null&&b!==undefined&&b!==null&&integer(a)!==integer(b))fail('field_conflict');
 return integer(a??b);
}
export function normalize99FoodOrder(response,scope){
 if(scope?.environment!=='sandbox')fail('sandbox_required');
 if(!object(response)||integer(response.errno)!==0||!object(response.data))fail('provider_error');
 const d=response.data,o=d.order_info;
 if(o!=null&&!object(o))fail('invalid_order_info');
 const orderId=exactId(d.order_id);
 if(orderId!==exactId(scope.orderId)||(o?.order_id!==undefined&&exactId(o.order_id)!==orderId))fail('order_mismatch');
 const shop=d.shop??o?.shop;
 if(!object(shop))fail('shop_missing');
 for(const s of [d.shop,o?.shop].filter(v=>v!==undefined&&v!==null)){
  if(!object(s)||exactId(s.shop_id)!==exactId(scope.shopId)||appShop(s.app_shop_id)!==appShop(scope.appShopId))fail('shop_mismatch');
 }
 const status=scopedField(d,o,'status'),deliveryType=scopedField(d,o,'delivery_type'),fulfillmentMode=scopedField(d,o,'fulfillment_mode');
 const payMethod=scopedField(d,o,'pay_method'),payChannel=scopedField(d,o,'pay_channel');
 const state=cancelled.has(status)?'cancelled':states.get(status);
 if(!state)fail('unknown_status');
 const mode=deliveryType===0&&fulfillmentMode===1?'pickup':deliveryType===1&&fulfillmentMode===0?'platform':deliveryType===2&&fulfillmentMode===0?'own':null;
 if(!mode)fail('unknown_delivery_mode');
 if(![1,2].includes(payMethod))fail('unknown_payment_method');
 const items=d.order_items??o?.order_items;
 if(!Array.isArray(items)||(d.order_items!=null&&!Array.isArray(d.order_items))||(o?.order_items!=null&&!Array.isArray(o.order_items)))fail('invalid_items');
 // No customer data, credentials or item contents are emitted. Financial/item mapping is separate.
 return Object.freeze({environment:'sandbox',orderId,shopId:exactId(shop.shop_id),appShopId:appShop(shop.app_shop_id),status,state,mode,payMethod,payChannel,itemCount:items.length,terminal:state==='cancelled'||state==='completed'});
}
const reasons=new Set([1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080]);
// Pure request planning only. Caller must verify fresh official state, permissions,
// durable operation journal, readiness and deadline before transport. No network here.
export function plan99FoodOrderAction(order,action,input={}){
 if(order?.environment!=='sandbox'||order.terminal)fail('action_blocked');
 const orderId=exactId(order.orderId);
 let path,extra={};
 switch(action){
  case 'confirm':if(order.status!==100)fail('state_blocked');path='/v1/order/order/confirm';break;
  case 'ready':if(order.status!==200)fail('state_blocked');path='/v1/order/order/ready';break;
  case 'verify_code':
   if(order.mode!=='own'||![400,500].includes(order.status))fail('state_blocked');
   if(typeof input.code!=='string'||!/^\d{4}$/.test(input.code))fail('invalid_code_format');
   path='/v1/order/selfdelivery/verifyDeliveryCode';extra={delivery_code:Number(input.code)};break;
  case 'pickup_finish':
   if(order.mode!=='pickup'||order.status!==200||input.handoverConfirmed!==true)fail('state_blocked');
   path='/v1/order/order/finish';break;
  case 'cancel':{
   if(![100,200,400,500].includes(order.status))fail('state_blocked');
   const id=integer(input.reasonId);
   if(!reasons.has(id)||([1060,1071,1072].includes(id)&&order.mode!=='own'))fail('invalid_reason');
   if(input.reason!==undefined&&typeof input.reason!=='string')fail('invalid_reason');
   const reason=input.reason?.trim()??'';
   if(id===1080&&!reason)fail('reason_required');
   path='/v1/order/order/cancel';extra={reason_id:id,...(reason?{reason}:{})};break;
  }
  default:fail('unknown_action');
 }
 return Object.freeze({path,method:'POST',orderId,parameters:Object.freeze(extra)});
}
