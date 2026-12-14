"""Final accounting projection, only after independently confirmed completion.

The operational payment record is deliberately not modified. This projection
does not infer merchant settlement or authorize a provider/customer charge.
"""
from finance_reconciliation import reconciliation_evidence, checked_snapshot
from verify_event import decode_event, APP_SHOP_ID

def prepare_completed_finance(admission,row,first,second,*,now):
    local=admission.get("receipt")
    if not isinstance(local,dict) or admission.get("state")!="unreconciled" or admission.get("status")!="accepted" or admission.get("preparation_status")!="completed":
        raise ValueError("local_completion_required")
    if (local.get("source"),local.get("environment"),local.get("external_order_id"),local.get("provider_finance_state"),local.get("provider_status"))!=("99food","production",admission.get("provider_order_id"),"unreconciled",600):
        raise ValueError("local_completion_identity")
    evidence=reconciliation_evidence(admission,row,first,second,now=now)
    if evidence["provider_status"]!=600:
        raise ValueError("official_completion_required")
    samples=[checked_snapshot(d) for d in (decode_event(row["payload"])["data"],first["data"],second["data"])]
    a,b,c=samples
    def amount(group,key,required=True):
        x,y,z=(v[group][key] for v in samples)
        if y!=z or (x is not None and y is not None and x!=y):
            raise ValueError("final_amount_conflict")
        if y is None and required:
            raise ValueError("final_amount_missing")
        return y
    subtotal=amount("amounts","order_price")
    discount=amount("amounts","items_discount")
    freight_discount=amount("amounts","delivery_discount")
    if subtotal<=0 or not 0<=discount<=subtotal:
        raise ValueError("final_product_amount")
    if amount("amounts","refund_price")!=0:
        raise ValueError("final_refund_requires_contract")
    # Explicit refunds or additional fees require their own accounting rule.
    for sample in samples:
        if sample["amounts"]["in_sale_refund_to_c_fee"] not in (None,0):
            raise ValueError("final_refund_requires_contract")
        if any(sample["fees"][k] not in (None,0) for k in ("small_order_price","total_tip_money","meal_top_up_price")) or sample["amounts"]["meal_top_up_price"] not in (None,0):
            raise ValueError("final_additional_fee_requires_contract")
    if any(b[k]!=c[k] or (a[k] is not None and b[k] is not None and a[k]!=b[k]) for k in ("payment_method","payment_channel")):
        raise ValueError("final_payment_identity")
    mode=local.get("logistics")
    if mode not in ("loja","marketplace"):
        raise ValueError("final_mode")
    # Preserve the independently verified operational payment/collection.
    if local.get("provider_operational_payment_verified") is not True:
        raise ValueError("operational_payment_not_verified")
    if local.get("provider_pay_channel")!=b["payment_channel"]:
        raise ValueError("operational_payment_conflict")
    if mode=="loja" and b["payment_method"]==2:
        if local.get("payment_online") is not False or local.get("courier_collection",{}).get("received") is not True:
            raise ValueError("local_collection_not_confirmed")
    elif b["payment_method"]==1:
        if local.get("payment_online") is not True or local.get("payment_status")!="paid":
            raise ValueError("local_online_not_confirmed")
    elif mode!="marketplace" or b["payment_method"]!=2:
        raise ValueError("final_payment_method")
    freight=amount("amounts","delivery_price",required=mode=="loja")
    service=amount("fees","service_price",required=mode=="loja")
    store_freight=amount("amounts","store_charged_delivery_price",required=mode=="marketplace")
    total=amount("amounts","real_pay_price",required=mode=="loja")
    if mode=="loja":
        if total!=subtotal-discount+freight+service:
            raise ValueError("final_total_conflict")
        if b["payment_method"]==2 and local.get("amount_to_collect")!=total/100:
            raise ValueError("final_collection_conflict")
        base=subtotal-discount
        gross=total
    else:
        # Existing Pitacco commercial basis, NOT the marketplace net payout.
        base=max(0,subtotal-discount-freight_discount-store_freight)
        gross=base
    return {"store_id":APP_SHOP_ID,"provider_order_id":admission["provider_order_id"],
            "request_id":evidence["request_id"],"event_digest":evidence["event_digest"],
            "observed_epoch":evidence["observed_epoch"],"provider_status":600,
            "mode":mode,"subtotal_cents":subtotal,"discount_cents":discount,
            "delivery_discount_cents":freight_discount,"freight_cents":freight,
            "service_cents":service,"store_freight_cents":store_freight,
            "customer_total_cents":total,"base_cents":base,"gross_cents":gross,
            "merchant_settlement_cents":None,"database_write_allowed":False}
