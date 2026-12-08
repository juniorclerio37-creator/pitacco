import {createIfoodShippingVaultReader} from '../_shared/ifood-shipping-vault-runtime.mjs';
import {buildShippingRequest} from './requests.mjs';
const root='https://merchant-api.ifood.com.br';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),svc=env('SUPABASE_SERVICE_ROLE_KEY'),pub=env('SUPABASE_ANON_KEY');
const legacyClientId=env('IFOOD_CLIENT_ID'),legacyClientSecret=env('IFOOD_CLIENT_SECRET');
const readShippingVault=createIfoodShippingVaultReader({env,rpc});
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const origins=new Set(['https://admin.pitacco.com.br','https://app.pitacco.com.br','http://tauri.localhost','https://tauri.localhost']);
let token='',expires=0,tokenIdentity='';
type TestCredential={clientId:string,clientSecret:string,revision:number};
async function rpc(name:string,body:unknown){
 const r=await fetch(url+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:svc,authorization:'Bearer '+svc,'content-type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(6000),redirect:'error'});
 if(!r.ok)throw Error('context');
 return r.json();
}
async function access(credential:TestCredential,force=false){
 const {clientId,clientSecret,revision}=credential;
 const identity=clientId+':'+revision;
 if(identity!==tokenIdentity){token='';expires=0;tokenIdentity=identity;}
 if(!force&&token&&Date.now()<expires)return token;
 const r=await fetch(root+'/authentication/v1.0/oauth/token',{method:'POST',body:new URLSearchParams({grantType:'client_credentials',clientId,clientSecret}),signal:AbortSignal.timeout(8000),redirect:'error'});
 if(!r.ok)throw Error('oauth-'+r.status);
 const d=await r.json();if(typeof d.accessToken!=='string'||!Number.isFinite(Number(d.expiresIn))||Number(d.expiresIn)<=0)throw Error('oauth-response');
 token=d.accessToken;expires=Date.now()+Math.max(0,Number(d.expiresIn)-60)*1000;return token;
}
async function providerRequest(credential:TestCredential,request:any){
 const a=await access(credential);const r=await fetch(root+request.path,{method:request.method,headers:{authorization:'Bearer '+a,'content-type':'application/json'},...(request.body?{body:JSON.stringify(request.body)}:{}),signal:AbortSignal.timeout(10000),redirect:'error'});
 if(r.status===401)token='';
 const d=await r.json().catch(()=>null);
 const code=typeof d?.code==='string'&&/^[a-zA-Z0-9_-]{1,80}$/.test(d.code)?d.code:null;
 return {ok:r.ok,status:r.status,code,data:d};
}
function safeQuote(d:any){
 if(!uuid.test(d?.id??'')||!Number.isFinite(Date.parse(d.expirationAt))||Date.parse(d.expirationAt)<=Date.now()||typeof d.quote?.netValue!=='number'||!Number.isFinite(d.quote.netValue)||d.quote.netValue<0)throw Error('quote-response');
 const number=(v:any)=>typeof v==='number'&&Number.isFinite(v)&&v>=0?v:null;
 return {id:d.id,expirationAt:d.expirationAt,createdAt:d.createdAt??null,distance:number(d.distance),preparationTime:number(d.preparationTime),grossValue:number(d.quote.grossValue),discount:number(d.quote.discount),raise:number(d.quote.raise),netValue:d.quote.netValue,deliveryTime:{min:number(d.deliveryTime?.min),max:number(d.deliveryTime?.max)}};
}
Deno.serve(async req=>{
 const origin=req.headers.get('origin')||'',auth=req.headers.get('authorization')||'';
 const headers:Record<string,string>={'cache-control':'no-store','vary':'Origin'};
 if(origins.has(origin)){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
 const reply=(status:number,body:unknown)=>Response.json(body,{status,headers});
 if(origin&&!origins.has(origin))return reply(403,{error:'Origem não autorizada.'});
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply(405,{error:'Use POST.'});
 if(!svc||!pub||(!readShippingVault&&(!legacyClientId||!legacyClientSecret)))return reply(503,{error:'Aplicativo de testes não configurado.'});
 if(!/^Bearer \S+$/.test(auth))return reply(401,{error:'Faça login no Pitacco.'});
 try{
  const raw=await req.text();if(raw.length>4096)return reply(413,{error:'Solicitação inválida.'});
  const d=JSON.parse(raw);if(!uuid.test(d.store_id??'')||!['status','poll_evidence','test_auth','inside_quote','outside_quote','details','booking_status','request_driver','cancel_driver','external_create','external_list','external_details','external_status','external_reasons','external_decision','external_return_receipt'].includes(d.action))return reply(400,{error:'Ação inválida.'});
  let actor:string|null=null;
  if(auth!=='Bearer '+svc){const r=await fetch(url+'/auth/v1/user',{headers:{apikey:pub,authorization:auth},signal:AbortSignal.timeout(6000),redirect:'error'});if(!r.ok)return reply(401,{error:'Sessão inválida.'});actor=(await r.json()).id;if(!uuid.test(actor??''))return reply(401,{error:'Conta inválida.'});}
  if(['inside_quote','details','booking_status','request_driver','cancel_driver'].includes(d.action)&&!uuid.test(d.order_id??''))return reply(400,{error:'Selecione um pedido de teste.'});
  let ctx:any;try{ctx=await rpc('pitacco_ifood_shipping_test_context',{p_store:d.store_id,p_actor:actor,p_order:['inside_quote','details','booking_status','request_driver','cancel_driver'].includes(d.action)?d.order_id:null})}catch{return reply(403,{error:'Apenas loja de homologação autorizada.'})}
  let credential:TestCredential;
  try{credential=readShippingVault?await readShippingVault():{clientId:legacyClientId,clientSecret:legacyClientSecret,revision:0};}
  catch{return reply(503,{error:'Credencial de homologação ativa indisponível. Confira Client ID e revisão no servidor.'});}
  const {clientId}=credential;
  const provider=(request:any)=>providerRequest(credential,request);
  if(d.action==='status')return reply(200,{environment:'test',client_id:clientId,credential_source:readShippingVault?'vault':'server',credential_revision:credential.revision,merchant_id:ctx.merchant_id,orders:ctx.orders,has_location:ctx.store_latitude!=null&&ctx.store_longitude!=null,mutations_enabled:true,external_create_enabled:true});
  if(d.action==='poll_evidence'){
   const evidence=await rpc('pitacco_ifood_shipping_test_poll_evidence',{p_merchant:ctx.merchant_id});
   return reply(200,{...evidence,environment:'test',client_id:clientId,merchant_id:ctx.merchant_id});
  }
  if(d.action==='test_auth'){
   // Compare the official test application before requesting a new token. Never
   // substitute a production credential, and never return a token or secret.
   if(!uuid.test(d.expected_client_id??'')||d.expected_client_id!==clientId)return reply(409,{error:'Client ID diferente do aplicativo de teste informado.'});
   try{await access(credential,true);return reply(200,{authenticated:true,client_id:clientId,checked_at:new Date().toISOString()});}
   catch(e){const m=e instanceof Error?e.message:'';return reply(200,{authenticated:false,client_id:clientId,checked_at:new Date().toISOString(),provider_http:/^oauth-\d{3}$/.test(m)?Number(m.slice(6)):null});}
  }
  const external=(action:string,data:unknown={})=>rpc('pitacco_ifood_shipping_external_test',{p_store:d.store_id,p_actor:actor,p_action:action,p_data:data});
  if(d.action==='external_list')return reply(200,{orders:await external('list')});
  if(d.action==='external_return_receipt'){
   if(!actor||!uuid.test(d.external_id??'')||d.confirmed!==true||!['apparently_intact','damaged','incomplete','not_assessed'].includes(d.package_condition))return reply(400,{error:'Confirme o recebimento físico e a condição do pacote.'});
   try{return reply(200,await rpc('pitacco_ifood_shipping_external_return_receipt',{p_store:d.store_id,p_actor:actor,p_external:d.external_id,p_condition:d.package_condition,p_confirmed:true}))}catch{return reply(409,{error:'Recebimento indisponível ou já registrado. Confira a ocorrência.'})}
  }
  if(['external_status','external_reasons','external_decision'].includes(d.action)){
   if(!uuid.test(d.external_id??''))return reply(400,{error:'Selecione um pedido externo de teste.'});
   const op=(action:string,data:unknown={})=>rpc('pitacco_ifood_shipping_external_operation',{p_store:d.store_id,p_actor:actor,p_external:d.external_id,p_action:action,p_data:data});
   const prePickup=(action:string,data:unknown={})=>rpc('pitacco_ifood_shipping_external_cancel_pre_pickup',{p_store:d.store_id,p_actor:actor,p_external:d.external_id,p_action:action,p_data:data});
   let state:any;try{state=await op('status');try{state=await prePickup('status')}catch{state={...state,pre_pickup_eligible:false}}}catch{return reply(403,{error:'Pedido externo não vinculado à homologação.'})}
   if(d.action==='external_status')return reply(200,state);
   if(state.terminal)return reply(409,{error:'Pedido de teste encerrado.'});
   if((d.action==='external_reasons'||d.decision==='cancel')&&state.pre_pickup_eligible!==true)return reply(409,{error:'Não foi confirmado que a entrega ainda está antes da coleta.'});
   if(d.decision==='cancel'&&d.package_at_store!==true)return reply(400,{error:'Confirme que o pedido ainda está na loja.'});
   const details=await provider(buildShippingRequest('details',{orderId:d.external_id}));
   if(!details.ok)return reply(200,{available:false,provider_http:details.status,provider_code:details.code});
   if(details.data?.id!==d.external_id||details.data?.merchant?.id!==ctx.merchant_id||details.data?.isTest!==true||details.data?.salesChannel!=='POS')return reply(409,{error:'Pedido externo de teste não confirmado pelo iFood.'});
   let reasons:any[]=[];
   if(d.action==='external_reasons'||d.decision==='cancel'){
    const r=await provider(buildShippingRequest('reasons',{orderId:d.external_id}));
    if(r.status!==204&&(!r.ok||!Array.isArray(r.data)))return reply(200,{available:false,provider_http:r.status,provider_code:r.code});
    reasons=(Array.isArray(r.data)?r.data:[]).filter((x:any)=>typeof x?.cancelCodeId==='string'&&/^\d{1,8}$/.test(x.cancelCodeId)&&typeof x.description==='string'&&x.description.trim().length>0&&x.description.length<=250).slice(0,100).map((x:any)=>({cancelCodeId:x.cancelCodeId,description:x.description}));
    if(d.action==='external_reasons')return reply(200,{available:true,reasons});
   }
   if(d.confirmed!==true||!['accept_address','deny_address','cancel'].includes(d.decision))return reply(400,{error:'Confirme a ação de homologação.'});
   let request:any;
   try{request=buildShippingRequest(d.decision,{orderId:d.external_id,reasonCode:d.reason_code,reasons,pendingAddress:{orderId:d.external_id,createdAt:state.address_requested_at},now:Date.now()})}catch{return reply(409,{error:'Motivo inválido ou solicitação de endereço expirada.'})}
   let claim:any;try{const payload={action:d.decision,request_id:d.request_id,reason_code:d.reason_code,package_at_store:d.package_at_store===true};claim=d.decision==='cancel'?await prePickup('claim',payload):await op('claim',payload)}catch{return reply(409,{error:'Ação já solicitada, expirada ou indisponível. Atualize o estado.'})}
   let http=0,code=null;
   try{const r=await provider(request);http=r.status;code=r.code}catch{/* ambiguous operation is never retried automatically */}
   const result=await op('finish',{action:d.decision,request_id:claim.request_id,attempt:claim.attempt,http});
   return reply(200,{...result,provider_code:code,...await op('status')});
  }
  if(d.action==='external_details'){
   if(!uuid.test(d.external_id??''))return reply(400,{error:'Selecione um pedido de homologação.'});
   const list=await external('list');
   if(!list.some((x:any)=>x.external_id===d.external_id&&x.state==='submitted'))return reply(403,{error:'Pedido externo não vinculado à homologação.'});
   const r=await provider(buildShippingRequest('details',{orderId:d.external_id}));
   if(!r.ok)return reply(200,{available:false,provider_http:r.status,provider_code:r.code});
   if(r.data?.id!==d.external_id||r.data?.merchant?.id!==ctx.merchant_id||r.data?.isTest!==true||r.data?.salesChannel!=='POS')return reply(409,{error:'Pedido externo de teste não confirmado pelo iFood.'});
   const pickup=r.data?.delivery?.pickupCode??r.data?.pickupCode;
   return reply(200,{available:true,pickupCode:typeof pickup==='string'&&/^[0-9a-zA-Z-]{1,32}$/.test(pickup)?pickup:null});
  }
  if(d.action==='external_create'){
   if(d.confirmed!==true||!uuid.test(d.quote_id??'')||typeof d.netValue!=='number')return reply(400,{error:'Confirme explicitamente a cotação de homologação.'});
   // Test merchant authorization above; never accept arbitrary merchant IDs or existing live orders.
   const quote=await external('get',{id:d.quote_id});
   let request;
   try{
    request=buildShippingRequest('create_order',{merchantId:ctx.merchant_id,quote,now:Date.now(),customer:'Cliente de homologação',phone:d.phone,address:d.address,merchantFee:0,preparationTime:600,prepaid:true,items:[{id:crypto.randomUUID(),name:'Item de teste Pitacco',quantity:1,unitPrice:1,optionsPrice:0}]});
   }catch{return reply(400,{error:'Dados do endereço, telefone ou cotação de teste inválidos.'})}
   let claim;
   try{claim=await external('claim',{id:d.quote_id,netValue:d.netValue,latitude:d.address.coordinates.latitude,longitude:d.address.coordinates.longitude})}
   catch{return reply(409,{error:'Cotação alterada, expirada, já utilizada ou solicitação anterior pendente de conciliação.'})}
   let http=0,code=null,externalId=null,tracking=null;
   try{
    const result=await provider(request);http=result.status;code=result.code;
    if(http===202&&uuid.test(result.data?.id??'')){
     externalId=result.data.id;
     if(typeof result.data.trackingUrl==='string'&&/^https:\/\/meupedido\.ifood\.com\.br\/[a-fA-F0-9-]{36}$/.test(result.data.trackingUrl))tracking=result.data.trackingUrl;
    }
   }catch{/* do not retry an ambiguous create */}
   const state=await external('finish',{id:d.quote_id,attempt:claim.attempt,http,external_id:externalId,tracking_url:tracking});
   return reply(200,{...state,provider_code:code,environment:'test'});
  }
  if(d.action==='outside_quote'){
   const latitude=d.latitude??ctx.store_latitude,longitude=d.longitude??ctx.store_longitude;
   let call;try{call=buildShippingRequest('outside_quote',{merchantId:ctx.merchant_id,latitude,longitude})}catch{return reply(400,{error:'Coordenadas inválidas.'})}
   const q=await provider(call);if(!q.ok)return reply(200,{available:false,provider_http:q.status,provider_code:q.code});
   const quote=safeQuote(q.data);await external('quote',{...quote,latitude,longitude});
   return reply(200,{available:true,environment:'test',quote});
  }
  const book=(action:string,data:unknown={})=>rpc('pitacco_ifood_shipping_test_booking',{p_action:action,p_store:d.store_id,p_actor:actor,p_order:d.order_id,p_data:data});
  const safeBooking=(b:any)=>({state:b.state,quote_id:b.quote_id,quote_amount:b.quote_amount,quote_expires_at:b.quote_expires_at,provider_http:b.provider_http,cancel_state:b.cancel_state||'none'});
  if(d.action==='booking_status')return reply(200,safeBooking(await book('status')));
  const details=await provider(buildShippingRequest('details',{orderId:ctx.external_id}));
  if(!details.ok)return reply(200,{available:false,provider_http:details.status,provider_code:details.code});
  if(details.data?.id!==ctx.external_id||details.data?.merchant?.id!==ctx.merchant_id||details.data?.isTest!==true)return reply(409,{error:'O iFood não confirmou pedido de teste desta loja.'});
  const code=details.data?.delivery?.pickupCode;
  const pickupCode=typeof code==='string'&&/^[0-9A-Za-z-]{1,32}$/.test(code)?code:null;
  if(d.action==='details')return reply(200,{order_id:ctx.external_id,pickupCode,deliveredBy:details.data?.delivery?.deliveredBy??null,environment:'test'});
  if(d.action==='cancel_driver'){
   if(d.confirmed!==true||details.data?.orderType!=='DELIVERY')return reply(400,{error:'Confirme o cancelamento exclusivo do entregador.'});
   const cancel=(action:string,data:unknown={})=>rpc('pitacco_ifood_cancel_driver_test',{p_store:d.store_id,p_actor:actor,p_order:d.order_id,p_action:action,p_data:data});
   let claim:any;try{claim=await cancel('claim')}catch{return reply(409,{error:'Cancelamento logístico indisponível neste estágio. O pedido permanece ativo.'})}
   let http=0,code=null;
   try{const result=await provider(buildShippingRequest('cancel_driver',{orderId:ctx.external_id}));http=result.status;code=result.code}catch{/* ambiguous cancellation: do not retry */}
   const result=await cancel('finish',{attempt:claim.attempt,http});
   return reply(200,{...result,provider_code:code,environment:'test'});
  }
  if(!ctx.eligible||details.data?.orderType!=='DELIVERY'||details.data?.delivery?.deliveredBy!=='MERCHANT')return reply(409,{error:'Pedido não elegível para troca de logística.'});
  if(d.action==='request_driver'){
   if(d.confirmed!==true||!uuid.test(d.quote_id??'')||typeof d.netValue!=='number'||!Number.isFinite(d.netValue)||d.netValue<0)return reply(400,{error:'Confirme a cotação e seu valor antes de solicitar.'});
   let claim:any;try{claim=await book('claim',{id:d.quote_id,netValue:d.netValue})}catch{return reply(409,{error:'Cotação expirada, alterada ou entrega já reservada. Atualize os dados.'})}
   let http=0,code=null;
   try{
    let call;try{call=buildShippingRequest('request_driver',{orderId:ctx.external_id,quote:claim,now:Date.now()})}catch{http=400;throw Error('expired quote')}
    const result=await provider(call);http=result.status;code=result.code;
   }catch{/* ambiguous request remains reserved; never repeat automatically */}
   let result:any;try{result=await book('finish',{attempt:claim.attempt,http})}catch{return reply(503,{error:'A entrega permanece reservada; consulte a situação antes de tentar novamente.'})}
   return reply(200,{...safeBooking(result),provider_code:code,environment:'test'});
  }
  const q=await provider(buildShippingRequest('inside_quote',{orderId:ctx.external_id}));
  if(!q.ok)return reply(200,{available:false,provider_http:q.status,provider_code:q.code,pickupCode});
  const quote=safeQuote(q.data);await book('quote',quote);
  return reply(200,{available:true,environment:'test',quote,pickupCode});
 }catch(e){const m=e instanceof Error?e.message:'';return reply(503,{error:'Consulta Shipping indisponível.',...(/^oauth-\d{3}$/.test(m)?{provider_http:Number(m.slice(6))}:{})})}
});
