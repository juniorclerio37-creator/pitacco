"""Prepare a finance-only promotion of an existing operational order.

The current production receipt projectors must verify both official reads.
No invented totals, no provider writes, no status/address/customer changes.
Initially supports orders still at provider status 100 or 200. Later status
reconciliation requires a separately verified contract.
"""
from finance_reconciliation import reconciliation_evidence
from financial_omission import complete_missing_finance
from project_order import request_id
from verify_event import APP_SHOP_ID

FINANCIAL_KEYS=frozenset((
    "subtotal","discount","delivery_fee_customer","delivery_fee_discount",
    "provider_service_fee","provider_store_charged_delivery",
    "provider_item_shop_subsidy","provider_freight_shop_subsidy",
    "provider_product_net","provider_gross_basis","provider_merchant_rule_basis",
    "provider_merchant_rule_basis_kind","provider_customer_total",
    "provider_customer_total_unknown","provider_gross","total","payment",
    "payment_status","payment_online","payment_on_delivery","collect_on_delivery",
    "amount_to_collect","provider_pay_channel","provider_payment_review",
    "provider_settlement_unverified","provider_verified_own",
    "provider_paid_own_verified","provider_original_payment_time",
    "provider_reported_payment_time","provider_verified_platform",
    "provider_platform_payment_on_delivery","provider_platform_store_collection",
    "change_for"
))

def prepare_finance_promotion(admission,row,first,second,*,now,prepare_own,prepare_platform):
    e=reconciliation_evidence(admission,row,first,second,now=now)
    if e["provider_status"] not in (100,200):
        raise ValueError("finance_promotion_state")
    oid=admission["provider_order_id"]
    local=admission.get("receipt")
    if not isinstance(local,dict) or admission.get("state")!="unreconciled":
        raise ValueError("finance_promotion_local_state")
    if (local.get("source"),local.get("environment"),local.get("external_order_id"),local.get("provider_finance_state"))!=("99food","production",oid,"unreconciled"):
        raise ValueError("finance_promotion_identity")
    mode=local.get("logistics")
    if mode not in ("loja","marketplace"):raise ValueError("finance_promotion_mode")
    fn=prepare_own if mode=="loja" else prepare_platform
    patches=[]
    for detail in (first,second):
        enriched=complete_missing_finance(row,detail,now=now)
        result=fn(enriched,oid,row["payload"])
        r=result.get("receipt")
        if result.get("review") or not isinstance(r,dict) or result.get("request_id")!=request_id(oid):
            raise ValueError("finance_projection_unverified")
        if (r.get("source"),r.get("environment"),r.get("external_order_id"),r.get("logistics"),r.get("provider_status"))!=("99food","production",oid,mode,e["provider_status"]):
            raise ValueError("finance_projection_scope")
        if r.get("provider_payment_review") is not False or r.get("provider_settlement_unverified") is not True:
            raise ValueError("finance_projection_payment")
        if r.get("payment_status") not in ("paid","pending") or type(r.get("payment_online")) is not bool:
            raise ValueError("finance_projection_payment")
        patches.append({k:v for k,v in r.items() if k in FINANCIAL_KEYS})
    if patches[0]!=patches[1]:
        raise ValueError("finance_projection_changed")
    return {"store_id":APP_SHOP_ID,"provider_order_id":oid,"request_id":request_id(oid),
            "event_digest":e["event_digest"],"observed_epoch":e["observed_epoch"],
            "provider_status":e["provider_status"],"financial_patch":patches[0],
            "merchant_settlement_verified":False,"database_write_allowed":False}
