import unittest
from test_project_order import fixture, ORDER
from pitacco_receipt import prepare_receipt, delivery_address_notes

def simple(online=False):
    f=fixture(method=1 if online else 2,channel=212 if online else 153)
    o=f["data"]["order_info"]
    o.update(status=100,pay_time=1797157691,change_for=0,
             receive_address={"first_name":"Cliente sintético",
                "formatted_address":"Endereço sintético","poi_lat":-22.74,
                "poi_lng":-43.42,"coordinate_type":"wgs84",
                "virtual_phone_number":"0000000","locator":"12345"},
             promotions=[])
    o["price"].update(items_discount=0,delivery_discount=0,real_price=3300,
        real_pay_price=3450,customer_need_paying_money=0 if online else 3450,
        others_fees={"coupon_discount":0,"service_price":150,
                     "total_tip_money":0,"small_order_price":0})
    return f

class ReceiptTests(unittest.TestCase):
    def test_cash(self):
        f=simple();f["data"]["order_info"]["change_for"]=5000
        p=prepare_receipt(f,ORDER)
        self.assertEqual(p["review"],[])
        r=p["receipt"]
        self.assertEqual(r["amount_to_collect"],34.5)
        self.assertEqual(r["subtotal"],30)
        self.assertEqual(r["change_for"],50)
        self.assertEqual(r["display_number"],"12")
        self.assertEqual(r["provider_dispatch"]["latitude"],-22.74)
        self.assertEqual(r["items"][0]["modifiers"][0]["name"],"Complemento")
        self.assertFalse(r["provider_sandbox"])
        self.assertFalse(p["operational_write_allowed"])
    def test_delivery_address_notes_preserve_long_reference(self):
        f=simple()
        reference="Ao lado da praça, portão azul. "*60
        a=f["data"]["order_info"]["receive_address"]
        a.update(complement="Casa 2",reference=reference,reference_point=reference)
        r=prepare_receipt(f,ORDER)["receipt"]
        self.assertEqual(r["notes"],"Complemento: Casa 2\nPonto de referência: "+reference.strip())
        self.assertEqual(r["address"],"Endereço sintético")
        self.assertEqual(delivery_address_notes({"reference":{},"remark":"Privacy Protection"}),"")
    def test_online_no_collection(self):
        r=prepare_receipt(simple(True),ORDER)["receipt"]
        self.assertEqual(r["payment_status"],"paid")
        self.assertFalse(r["collect_on_delivery"])
        self.assertEqual(r["amount_to_collect"],0)
    def test_promotions_not_guessed(self):
        p=prepare_receipt(fixture(),ORDER)
        self.assertIsNone(p["receipt"])
        self.assertIn("promotion_contract_review",p["review"])
    def test_mismatch(self):
        f=simple()
        f["data"]["order_info"]["price"]["customer_need_paying_money"]=3000
        self.assertIn("collection_reconciliation",prepare_receipt(f,ORDER)["review"])
    def test_missing_address(self):
        f=simple();del f["data"]["order_info"]["receive_address"]
        self.assertIsNone(prepare_receipt(f,ORDER)["receipt"])
    def test_payment_evidence_required(self):
        f=simple(True);del f["data"]["order_info"]["pay_time"]
        self.assertIn("online_payment_evidence_missing",prepare_receipt(f,ORDER)["review"])

if __name__=="__main__":
    unittest.main()
