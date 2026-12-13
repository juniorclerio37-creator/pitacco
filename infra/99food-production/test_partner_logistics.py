import unittest
from partner_logistics import partner_status
from test_verify_event import fixture as event_fixture
from test_project_order import fixture as detail_fixture, ORDER

class PartnerTests(unittest.TestCase):
    def event(self,status):
        return event_fixture(type="deliveryStatus",data={"order_id":ORDER,"delivery_status":status})
    def test_partner_milestones(self):
        expected={120:"courier_on_way",130:"courier_arrived",140:"in_delivery",
                  150:"customer_arrived",160:"checking",170:"attention",
                  180:"reassigning",190:"attention"}
        for status,state in expected.items():
            with self.subTest(status=status):
                result=partner_status(self.event(status),detail_fixture("platform"))
                self.assertEqual(result["state"],state)
                self.assertEqual(result["provider"],"99food")
                self.assertFalse(result["own_courier_eligible"])
                self.assertFalse(result["new_dispatch_allowed"])
    def test_completion_needs_official_detail(self):
        f=detail_fixture("platform")
        f["data"]["order_info"]["status"]=600
        self.assertEqual(partner_status(self.event(140),f)["state"],"delivered")
        f["data"]["order_info"]["status"]=921
        self.assertEqual(partner_status(self.event(160),f)["state"],"attention")
    def test_own_not_classified_as_partner(self):
        self.assertIsNone(partner_status(self.event(140),detail_fixture("own")))
    def test_pickup_not_classified_as_partner(self):
        self.assertIsNone(partner_status(self.event(140),detail_fixture("pickup")))

if __name__=="__main__":
    unittest.main()
