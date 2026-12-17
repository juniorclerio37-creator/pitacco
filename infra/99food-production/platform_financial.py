"""Native marketplace financial projection for sparse production details.

A missing customer total, courier-to-store payment or settlement must never
be silently substituted with a subtotal, the store's freight or zero.
The verified product-only values are separate from operational admission.
"""
from project_order import project
from shop_scope import LEGACY_SCOPE

def native_financial_preview(response, order_id, *, scope=LEGACY_SCOPE):
    p=project(response,order_id,scope=scope)
    if p["mode"]!="platform":
        raise ValueError("native_platform_required")
    a=p["price_cents"]
    f=p["other_fees_cents"]
    promos=p["promotions"]
    blockers=[x for x in p["review"] if x!="collection_amount_missing"]
    subtotal=a["order_price"]
    discount=a["items_discount"]
    product_net=None
    if discount is None or discount>subtotal:
        blockers.append("invalid_item_discount")
    else:
        product_net=subtotal-discount
    item_subsidy=None
    freight_subsidy=None
    if promos is not None:
        if scope==LEGACY_SCOPE:
            item_promos=[x for x in promos if x["promo_type"]==2]
            freight_promos=[x for x in promos if x["promo_type"]==3]
        else:
            item_promos=[x for x in promos if
                x["promo_type"]==2 or
                (x["promo_type"]==11
                 and p["payment_method"]==1
                 and x["shop_subside_price"]==0)]
            freight_promos=[x for x in promos if
                x["promo_type"]==3 or
                (x["promo_type"]==12
                 and p["payment_method"]==1
                 and x["shop_subside_price"]==0)]
        if len(item_promos)+len(freight_promos)!=len(promos):
            blockers.append("promotion_type_review")
        elif (sum(x["promo_discount"] for x in item_promos)!=discount
              or sum(x["promo_discount"] for x in freight_promos)!=a["delivery_discount"]
              or any(x["shop_subside_price"]>x["promo_discount"] for x in promos)):
            blockers.append("promotion_reconciliation")
        else:
            item_subsidy=sum(x["shop_subside_price"] for x in item_promos)
            freight_subsidy=sum(x["shop_subside_price"] for x in freight_promos)
    if a["real_pay_price"] is None:
        blockers.append("customer_total_not_provided")
    if a["real_price"] is None:
        blockers.append("provider_gross_not_provided")
    if p["payment_method"]==2 and p["collection_cents"] is None:
        blockers.append("platform_payment_amount_not_provided")
    # Merchant-requested operational financial basis, not provider settlement.
    # The named store freight field is distinct from customer freight (which
    # can be zero); do not silently replace a missing value with zero.
    # Customer service charges and merchant subsidy metadata are not deducted
    # again; those subsidies are already components of the promotion amounts.
    freight=a["store_charged_delivery_price"]
    freight_discount=a["delivery_discount"]
    financial_basis=None
    if product_net is not None and freight is not None and freight_discount is not None:
        financial_basis=max(0,product_net-freight_discount-freight)
    else:
        blockers.append("financial_basis_incomplete")
    return {
        "logistics":"marketplace",
        "provider_status":p["provider_status"],
        "payment_method":p["payment_method"],
        "payment_channel":p["payment_channel"],
        "own_courier_collection_allowed":False,
        "own_assignment_allowed":False,
        "product_subtotal_cents":subtotal,
        "product_discount_cents":discount,
        "product_net_cents":product_net,
        "merchant_rule_basis_cents":financial_basis,
        "merchant_rule_basis_kind":"products_minus_item_and_delivery_discounts_minus_store_freight",
        "item_shop_subsidy_cents":item_subsidy,
        "freight_shop_subsidy_cents":freight_subsidy,
        "store_charged_freight_cents":a["store_charged_delivery_price"],
        "customer_freight_cents":a["delivery_price"],
        "customer_freight_discount_cents":a["delivery_discount"],
        "service_fee_cents":f["service_price"],
        "customer_total_cents":a["real_pay_price"],
        "provider_gross_cents":a["real_price"],
        "platform_courier_to_store_cents":p["collection_cents"],
        "merchant_settlement_verified":False,
        "operational_write_allowed":False,
        "review":sorted(set(blockers)),
    }
