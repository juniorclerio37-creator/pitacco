"""Reconcile explicit own-fleet item promotions, in integer cents.

The observed cash-order shape is not a settlement statement. Coupon metadata
may mirror the item discount; it is never subtracted a second time.
This helper performs no provider or database writes.
"""

def reconcile_item_promotion(p):
    a=p["price_cents"]
    f=p["other_fees_cents"]
    promos=p["promotions"]
    def nonnegative(value):
        return type(value) is int and value>=0
    subtotal=a["order_price"]
    discount=a["items_discount"]
    freight=a["delivery_price"]
    service=f["service_price"]
    total=a["real_pay_price"]
    if not all(nonnegative(v) for v in (subtotal,discount,freight,service,total)) or subtotal<=0 or discount>subtotal:
        raise ValueError("invalid_promotion_amounts")
    # Only the verified type-2 item promotion contract is supported here.
    # Unknown coupon/freight promotion shapes require separate reconciliation.
    if p["mode"]!="own" or a["delivery_discount"]!=0 or not isinstance(promos,list) or not promos:
        raise ValueError("unsupported_promotion_shape")
    for promo in promos:
        if promo.get("promo_type")!=2 or not nonnegative(promo.get("promo_discount")) or not nonnegative(promo.get("shop_subside_price")) or promo["shop_subside_price"]>promo["promo_discount"]:
            raise ValueError("unsupported_promotion_shape")
    if sum(x["promo_discount"] for x in promos)!=discount or discount<=0:
        raise ValueError("promotion_reconciliation")
    if f["coupon_discount"] not in (0,discount):
        raise ValueError("coupon_reconciliation")
    if any(v not in (0,None) for v in (f["small_order_price"],f["total_tip_money"],f["meal_top_up_price"],a["meal_top_up_price"],a["in_sale_refund_to_c_fee"])) or a["refund_price"]!=0:
        raise ValueError("additional_fee_or_refund_review")
    if subtotal-discount+freight+service!=total:
        raise ValueError("customer_total_mismatch")
    collection=p["collection_cents"]
    if (p["payment_method"]==2 and (collection!=total or total<=0)) or (p["payment_method"]==1 and collection!=0) or p["payment_method"] not in (1,2):
        raise ValueError("collection_reconciliation")
    subsidy=sum(x["shop_subside_price"] for x in promos)
    return {"product_subtotal_cents":subtotal,"product_discount_cents":discount,
            "shop_subsidy_cents":subsidy,"remaining_promotion_cents":discount-subsidy,
            "customer_freight_cents":freight,"service_fee_cents":service,
            "customer_total_cents":total,"collection_cents":collection,
            "merchant_settlement_verified":False}
