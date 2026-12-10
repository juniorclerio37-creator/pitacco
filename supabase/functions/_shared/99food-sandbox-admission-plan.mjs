// Staged adapter for validated V8 sandbox previews. This does not write orders,
// authorize receipt of real events, or remove any unresolved financial blocker.
// Provider IDs remain strings, including values outside JS safe integer range.
import {createHash} from 'node:crypto';
const fail=code=>{throw Error(code)};
const id=v=>typeof v==='string'&&/^[0-9]{1,32}$/.test(v)?v:fail('invalid_provider_id');
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)?v.toLowerCase():fail('invalid_store');
const cents=v=>{if(!Number.isSafeInteger(v)||v<0)fail('invalid_cents');return v};
const brl=v=>cents(v)/100;
export function sandboxRequestId(scope){
 if(scope?.environment!=='sandbox')fail('sandbox_required');
 const store=uuid(scope.storeId),app=id(scope.appId),shop=id(scope.shopId),appShop=id(scope.appShopId),order=id(scope.orderId);
 // Stable across credential rotation and webhook retries. Separate from production.
 const b=createHash('sha256').update(JSON.stringify(['pitacco','99food','sandbox',store,app,shop,appShop,order])).digest().subarray(0,16);
 b[6]=(b[6]&15)|128;b[8]=(b[8]&63)|128;
 const h=b.toString('hex');return [h.slice(0,8),h.slice(8,12),h.slice(12,16),h.slice(16,20),h.slice(20)].join('-');
}
export function planSandboxAdmission(scope,verified){
 const request_id=sandboxRequestId(scope);
 if(!Number.isSafeInteger(scope.revision)||scope.revision<1)fail('invalid_revision');
 if(verified?.operational_write_allowed!==false||!Array.isArray(verified.blockers))fail('validated_preview_required');
 const r=verified.receipt;
 if(!r||r.is_test!==true||r.test!==true||r.source!=='99food'||r.external_order_id!==scope.orderId)fail('receipt_scope_mismatch');
 if(r.logistics!=='loja')fail('unsupported_mode');
 if(typeof r.display_number!=='string'||!/^\d{1,12}$/.test(r.display_number))fail('display_number_required');
 if(!Array.isArray(r.items)||r.items.length<1)fail('items_required');
 const gross=brl(verified.customer_total_cents),subtotal=brl(verified.commission_base_cents);
 const delivery=brl(verified.delivery_fee_customer_cents),service=brl(verified.service_fee_cents);
 if(r.total!==gross||r.subtotal!==subtotal||r.discount!==0||r.delivery_fee_customer!==delivery||r.provider_service_fee!==service
 ||verified.customer_total_cents!==verified.commission_base_cents+verified.delivery_fee_customer_cents+verified.service_fee_cents)fail('amount_mismatch');
 if(verified.merchant_net_cents!==null)fail('unverified_settlement');
 if(r.collect_on_delivery!==true||r.payment_status!=='pending'||r.payment!=='CASH'||r.amount_to_collect!==gross||r.provider_payment_review!==false)fail('unsupported_payment');
 if(r.change_for!=null&&(!Number.isFinite(r.change_for)||r.change_for<gross))fail('invalid_change');
 // Caller must separately authenticate provider data, lock the current account,
 // enforce financial gate and sandbox-only store binding, and review every blocker.
 return {operational_write_allowed:false,blockers:[...new Set([...verified.blockers,'operational_admission_unverified','financial_gross_and_fee_contract_unverified','sandbox_side_effect_isolation_unverified'])],
 request_id,order:{store_id:uuid(scope.storeId),channel:'99Food',source:'99food',status:'pending',preparation_status:'preparing',gross,request_id,
 receipt:{...r,environment:'sandbox',external_order_number:r.display_number}}};
}
