// 99Food sandbox-only HTTP transport. The caller must authenticate and bind the
// current account/token before every request. Never send credentials to a client.
import {exactId} from './99food-order-core.mjs';
const origin='https://openapi.99food.com';
const paths=Object.freeze({confirm:'/v1/order/order/confirm',ready:'/v1/order/order/ready',verify_code:'/v1/order/selfdelivery/verifyDeliveryCode',cancel:'/v1/order/order/cancel'});
const fail=code=>{throw Error(code)};
function exactJson(raw){
 JSON.parse(raw);
 return JSON.parse(raw.replace(/"(?:\\[\s\S]|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g,x=>/^-?\d{16,}$/.test(x)?JSON.stringify(x):x));
}
async function read(response,max){
 let n=0;const chunks=[];
 if(!response.body)fail('empty_provider_response');
 for await(const chunk of response.body){n+=chunk.length;if(n>max)fail('provider_response_limit');chunks.push(chunk);}
 const bytes=new Uint8Array(n);let offset=0;for(const c of chunks){bytes.set(c,offset);offset+=c.length;}
 return exactJson(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
}
function check(scope){
 if(scope?.environment!=='sandbox'||typeof scope.orderId!=='string'||typeof scope.shopId!=='string'||typeof scope.appId!=='string'||typeof scope.appShopId!=='string'||!scope.appShopId||!Number.isSafeInteger(scope.revision)||scope.revision<1)fail('sandbox_scope_required');
 exactId(scope.orderId);exactId(scope.shopId);exactId(scope.appId);
 if(scope.orderId===scope.shopId||scope.orderId===scope.appId)fail('invalid_order_id');
}
export function createSandboxTransport({getToken,fetchImpl=fetch}){
 if(typeof getToken!=='function'||typeof fetchImpl!=='function')fail('transport_dependencies_required');
 const token=async scope=>{check(scope);const a=await getToken(scope);if(!a||a.environment!=='sandbox'||a.storeId!==scope.storeId||a.appId!==scope.appId||a.shopId!==scope.shopId||a.appShopId!==scope.appShopId||a.revision!==scope.revision||typeof a.token!=='string'||!a.token||a.token.length>4096||!Number.isSafeInteger(a.expiration)||a.expiration<=Date.now()/1000+30)fail('token_scope_or_expiration');return a.token;};
 return {
  async detail(scope){
   const auth=await token(scope);
   const url=new URL('/v1/order/order/detail',origin);
   url.search=new URLSearchParams({auth_token:auth,order_id:scope.orderId});
   try{
    const r=await fetchImpl(url,{method:'GET',redirect:'error',cache:'no-store',signal:AbortSignal.timeout(8000)});
    if(!r.ok)fail('provider_detail_http');
    return await read(r,2*1024*1024);
   }catch{fail('provider_detail_unavailable')}
  },
  async send(scope,plan){
   check(scope);
   if(plan?.method!=='POST'||plan.orderId!==scope.orderId||!Object.values(paths).includes(plan.path))fail('invalid_action_plan');
   const params=plan.parameters;
   if(!params||typeof params!=='object'||Array.isArray(params))fail('invalid_action_plan');
   const isCode=plan.path===paths.verify_code;
   const isCancel=plan.path===paths.cancel;
   if(isCancel){
    if(![1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080].includes(params.reason_id)
     ||Object.keys(params).some(k=>!['reason_id','reason'].includes(k))
     ||(params.reason!==undefined&&(typeof params.reason!=='string'||!params.reason.trim()||params.reason.length>200))
     ||(params.reason_id===1080&&!params.reason))fail('invalid_action_parameters');
   }else if(isCode?Object.keys(params).length!==1||!Number.isSafeInteger(params.delivery_code)||params.delivery_code<0||params.delivery_code>9999:Object.keys(params).length!==0)fail('invalid_action_parameters');
   const auth=await token(scope);
   // The provider uses a numeric int64 ID. Never cast it to JS Number.
   const body='{"auth_token":'+JSON.stringify(auth)+',"order_id":'+scope.orderId+(isCode?',"delivery_code":'+String(params.delivery_code):isCancel?',"reason_id":'+String(params.reason_id)+(params.reason!==undefined?',"reason":'+JSON.stringify(params.reason):''):'')+'}';
   try{
    const r=await fetchImpl(new URL(plan.path,origin),{method:'POST',headers:{'content-type':'application/json'},body,redirect:'error',cache:'no-store',signal:AbortSignal.timeout(9000)});
    const v=await read(r,65536);
    return {httpOk:r.ok,errno:Number.isSafeInteger(v.errno)?v.errno:null,data:v.data===true};
   }catch{fail('provider_action_unconfirmed')}
  }
 };
}
