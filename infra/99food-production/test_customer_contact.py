import unittest
from customer_contact import brazil_phone,real_customer_phone,contact_from_detail,attach_agreed_contact
from contact_source_patch import patch_source

PHONE="21987654321"
VIRTUAL="21987654322"
def detail(phone=PHONE):
    return {"errno":0,"data":{"order_info":{"receive_address":{
        "phone":phone,"calling_code":"+55","country_code":"BR","virtual_phone_number":VIRTUAL}}}}
def receipt():
    return {"source":"99food","environment":"production","logistics":"loja"}
class ContactTests(unittest.TestCase):
    def test_normalizes_documented_phone(self):
        for value in (PHONE,"+55"+PHONE,"(21) 98765-4321","55"+PHONE):
            self.assertEqual(brazil_phone(value,"55"),"+55"+PHONE)
    def test_rejects_masked_and_virtual(self):
        for value in ("Privacy Protection","21*****4321","08001234567","",None):
            self.assertIsNone(real_customer_phone({"phone":value,"calling_code":"55"}))
        self.assertIsNone(real_customer_phone({"phone":PHONE,"virtual_phone_number":"+55"+PHONE}))
        self.assertIsNone(brazil_phone(PHONE,"1"))
    def test_contact_independent_and_scoped(self):
        r=receipt()
        attach_agreed_contact(r,contact_from_detail(detail()),detail())
        self.assertEqual(r["customer_phone"],"+55"+PHONE)
        r=receipt()
        attach_agreed_contact(r,contact_from_detail(detail()),detail(VIRTUAL))
        self.assertNotIn("customer_phone",r)
        r=receipt();r["logistics"]="marketplace"
        attach_agreed_contact(r,contact_from_detail(detail()),detail())
        self.assertNotIn("customer_phone",r)
    def test_patch_runs_after_equality(self):
        src="""def process_new_order(row,reader,admit):
    detail=reader.detail(1)
    candidate={"receipt":{"source":"99food","environment":"production","logistics":"loja"}}
    detail=reader.detail(1)
    fresh={"receipt":{"source":"99food","environment":"production","logistics":"loja"}}
    if fresh!=candidate:return "review"
    result=admit(1,2,3,4,candidate["receipt"])
    return result
"""
        ns={};exec(patch_source(src),ns)
        class Reader:
            def __init__(self,values):self.values=iter(values)
            def detail(self,oid):return next(self.values)
        for second,expected in ((detail(),"+55"+PHONE),(detail("21987654323"),None),(detail(None),None)):
            result=ns["process_new_order"]({},Reader([detail(),second]),lambda *args:args[-1])
            self.assertEqual(result.get("customer_phone"),expected)
        with self.assertRaises(ValueError):patch_source(patch_source(src))
if __name__=="__main__":unittest.main()
