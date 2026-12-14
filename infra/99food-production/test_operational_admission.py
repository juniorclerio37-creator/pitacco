import copy
import hashlib
import json
import unittest
from operational_admission import verified_operational_candidate
from test_project_order import fixture,ORDER
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID

NOW=1797240000
def make_row(original):
    d=copy.deepcopy(original["data"])
    d["order_info"]["status"]=100
    raw=json.dumps({"type":"orderNew","app_id":APP_ID,"app_shop_id":APP_SHOP_ID,
                    "timestamp":NOW-30,"data":d}).encode()
    return {"app_id":APP_ID,"app_shop_id":APP_SHOP_ID,"shop_id":SHOP_ID,
        "event_type":"orderNew","order_id":str(ORDER),"provider_timestamp":NOW-30,
        "payload":raw,"body_sha256":hashlib.sha256(raw).hexdigest()}

class IndependentAdmissionTests(unittest.TestCase):
    def candidate(self,f,g=None,row=None):
        return verified_operational_candidate(row or make_row(f),f,g or copy.deepcopy(f),now=NOW)
    def test_all_modes_and_unknown_finance(self):
        for mode in ("own","platform","pickup"):
            for method,channel in ((1,260),(2,153),(2,264),(999,98765),(None,None)):
                with self.subTest(mode=mode,method=method,channel=channel):
                    f=fixture(mode);i=f["data"]["order_info"]
                    i["pay_method"]=method;i["pay_channel"]=channel
                    i["price"]={"order_price":None,"items_discount":"unknown","others_fees":None}
                    i["promotions"]=[{"promo_type":999,"promo_discount":None,"shop_subside_price":None}]
                    i["order_items"][0].update(sku_price=None,total_price="unavailable",real_price=-1)
                    c=self.candidate(f)
                    self.assertEqual(c["operational"]["mode"],mode)
                    self.assertEqual(c["operational"]["items"][0]["quantity"],2)
                    self.assertFalse(c["collection_allowed"])
                    self.assertFalse(c["accounting_allowed"])
                    self.assertFalse(c["database_write_allowed"])
    def test_absent_financial_fields_and_modifiers(self):
        f=fixture();i=f["data"]["order_info"]
        for k in ("pay_method","pay_channel","price","promotions"):i.pop(k)
        i["order_items"][0].pop("sku_price")
        i["order_items"][0]["sub_item_list"][0].pop("total_price")
        c=self.candidate(f)
        self.assertEqual(c["operational"]["items"][0]["modifiers"][0]["name"],"Complemento")
    def test_financial_change_does_not_change_identity(self):
        f=fixture();g=copy.deepcopy(f)
        g["data"]["order_info"]["price"]={"order_price":0,"items_discount":99999}
        g["data"]["order_info"]["promotions"]=None
        g["data"]["order_info"]["pay_channel"]=23456
        self.assertEqual(self.candidate(f,g)["finance_state"],"unverified")
    def test_wrong_shop_and_cancelled_and_item_change_rejected(self):
        f=fixture()
        for key,value in (("status",600),("status",921),("country","MX"),("is_test",True),("order_index",999),("delivery_type",1)):
            g=copy.deepcopy(f);g["data"]["order_info"][key]=value
            with self.assertRaises(ValueError):self.candidate(f,g)
        g=copy.deepcopy(f);g["data"]["order_info"]["shop"]["shop_id"]=123
        with self.assertRaises(ValueError):self.candidate(f,g)
        g=copy.deepcopy(f);g["data"]["order_info"]["order_items"][0]["amount"]=3
        with self.assertRaises(ValueError):self.candidate(f,g)
    def test_event_integrity_and_original_items(self):
        f=fixture();r=make_row(f);r["body_sha256"]="0"*64
        with self.assertRaises(ValueError):self.candidate(f,row=r)
        g=copy.deepcopy(f);g["data"]["order_info"]["order_items"][0]["amount"]=3
        with self.assertRaises(ValueError):self.candidate(g,row=make_row(f))
    def test_zero_full_discount_and_sparse_values(self):
        f=fixture();i=f["data"]["order_info"]
        i["price"]={"order_price":1000,"items_discount":1000,"delivery_discount":500,"real_pay_price":0}
        i["promotions"]=[{"promo_type":12,"promo_discount":500,"shop_subside_price":0},
            {"promo_type":777,"promo_discount":1000,"shop_subside_price":1000}]
        self.assertEqual(self.candidate(f)["finance_state"],"unverified")
if __name__=="__main__":unittest.main()
