import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from operational_receipt import prepare_operational_receipt

class OperationalReceiptTests(unittest.TestCase):
    def test_missing_amounts_do_not_prevent_operational_receipt(self):
        for mode,expected in (("own","loja"),("platform","marketplace"),("pickup","retirada")):
            f=fixture(mode);i=f["data"]["order_info"]
            i.pop("price");i["pay_channel"]=98765
            r=prepare_operational_receipt(make_row(f),f,f,now=NOW)
            self.assertEqual(r["receipt"]["logistics"],expected)
            self.assertEqual(r["receipt"]["items"][0]["quantity"],2)
            self.assertIsNone(r["gross"]);self.assertIsNone(r["fees"])
            self.assertIsNone(r["receipt"]["total"])
            self.assertIsNone(r["receipt"]["amount_to_collect"])
            self.assertFalse(r["database_write_allowed"])
    def test_preserve_zero_and_known_total_without_assuming_payment(self):
        f=fixture();f["data"]["order_info"]["price"]["real_pay_price"]=0
        r=prepare_operational_receipt(make_row(f),f,f,now=NOW)["receipt"]
        self.assertEqual(r["total"],0)
        self.assertEqual(r["payment_status"],"unknown")
        self.assertIsNone(r["collect_on_delivery"])
    def test_stable_wgs84_point_only_for_own_delivery(self):
        f=fixture();f["data"]["order_info"]["receive_address"]={
          "formatted_address":"Endereço de teste","poi_lat":-22.75,"poi_lng":-43.45,"coordinate_type":"wgs84"}
        r=prepare_operational_receipt(make_row(f),f,f,now=NOW)["receipt"]
        self.assertEqual(r["provider_dispatch"],{"latitude":-22.75,"longitude":-43.45})
        g=copy.deepcopy(f);g["data"]["order_info"]["receive_address"]["poi_lat"]=-22.76
        r=prepare_operational_receipt(make_row(f),f,g,now=NOW)["receipt"]
        self.assertNotIn("provider_dispatch",r)
    def test_terminal_and_wrong_scope_never_create_receipt(self):
        f=fixture();g=copy.deepcopy(f);g["data"]["order_info"]["status"]=600
        with self.assertRaises(ValueError):prepare_operational_receipt(make_row(f),f,g,now=NOW)
    def test_independent_known_item_and_modifier_prices(self):
        f=fixture();r=prepare_operational_receipt(make_row(f),f,f,now=NOW)["receipt"]
        self.assertEqual(r["items"][0]["unit_price"],14)
        self.assertEqual(r["items"][0]["total"],30)
        self.assertEqual(r["items"][0]["modifiers"][0]["total"],2)
        g=copy.deepcopy(f)
        g["data"]["order_info"]["order_items"][0]["sku_price"]=2000
        g["data"]["order_info"]["order_items"][0]["sub_item_list"][0]["total_price"]=None
        r=prepare_operational_receipt(make_row(f),f,g,now=NOW)["receipt"]
        self.assertIsNone(r["items"][0]["unit_price"])
        self.assertEqual(r["items"][0]["total"],30)
        self.assertIsNone(r["items"][0]["modifiers"][0]["total"])
        self.assertEqual(r["items"][0]["modifiers"][0]["quantity"],1)
if __name__=="__main__":unittest.main()

