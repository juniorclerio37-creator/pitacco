import copy
import unittest
from scoped_customer_contact import real_customer_phone
from test_multishop_admission import scope,detail,event
from provider_reader import ProductionReader
from admission_worker import process_new_order

class ScopedCustomerContactTests(unittest.TestCase):
    def test_explicit_phone_only(self):
        self.assertEqual(real_customer_phone({"phone":"(21) 99999-0001","calling_code":"55"}),"+5521999990001")
        self.assertIsNone(real_customer_phone({"phone":"21999990001","virtual_phone_number":"+5521999990001"}))
        self.assertIsNone(real_customer_phone({"virtual_phone_number":"21999990001","locator":"1234"}))
        self.assertIsNone(real_customer_phone({"phone":"21999990001","country_code":"US"}))
    def test_contact_agreement_is_optional_for_admission(self):
        for i in (1,2,3):
            s=scope(i)
            a=detail(s)
            a["data"]["order_info"]["receive_address"]["phone"]="21999990001"
            for agrees in (True,False):
                b=copy.deepcopy(a)
                if not agrees:b["data"]["order_info"]["receive_address"]["phone"]="21999990002"
                reads=iter((a,b))
                reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:next(reads),scope=s)
                def admit(store,req,dg,ts,r):
                    self.assertEqual(r.get("customer_phone"),"+5521999990001" if agrees else None)
                    return {"status":"admitted"}
                self.assertEqual(process_new_order(event(s),reader,admit,enabled=True,scope=s,now=lambda:1797157695)["status"],"admitted")
