import datetime as dt
import json
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
import agent
import broker

def comment(cid=1, body="/pitacco-vps health", user_id=42, age=1):
    stamp=dt.datetime.fromtimestamp(time.time()-age,dt.timezone.utc).isoformat()
    return {"id":cid,"body":body,"user":{"id":user_id,"type":"User"},
            "author_association":"OWNER","created_at":stamp,"updated_at":stamp}

class TestProtocol(unittest.TestCase):
    def test_commands(self):
        for op in agent.SIMPLE:
            self.assertEqual(agent.parse("/pitacco-vps "+op),{"op":op})
            self.assertEqual(broker.validate({"op":op}),op)
        self.assertEqual(agent.parse("/pitacco-vps job deploy "+"a"*64),
                         {"op":"job","name":"deploy","sha256":"a"*64})
    def test_reject_shell(self):
        for s in ["/pitacco-vps shell id","/pitacco-vps health;id",
                  "/pitacco-vps health extra","/pitacco-vps job ../x "+"a"*64,
                  "/pitacco-vps job x arbitrary","/pitacco-vps backup\nrm -rf /"]:
            self.assertIsNone(agent.parse(s))
        for r in [{"op":"shell"},{"op":"health","cmd":"id"},
                  {"op":"job","name":"../x","sha256":"a"*64},{"op":[]},None]:
            with self.assertRaises((ValueError,TypeError)):
                broker.validate(r)
    def test_auth(self):
        c=comment()
        self.assertTrue(agent.authorized(c,42,time.time()-10,time.time()))
        self.assertFalse(agent.authorized(c,43,time.time()-10,time.time()))
        self.assertFalse(agent.authorized(comment(age=901),42,0,time.time()))
        self.assertFalse(agent.authorized(c,42,time.time(),time.time()))
        c["updated_at"]="2027-01-01T00:00:00Z"
        self.assertFalse(agent.authorized(c,42,0,time.time()))
    def test_public_repo_fails_closed(self):
        cfg={"repo":"owner/control","repo_id":3,"owner_id":42}
        with patch.object(agent,"api",return_value={"private":False,"visibility":"public","id":3,"owner":{"id":42},"full_name":"owner/control"}):
            with self.assertRaises(ValueError):
                agent.private_repo("fake",cfg)
    def test_push_health_is_aggregate_and_fails_closed(self):
        with patch.object(broker,"sql",return_value='{"enabled":true,"registered_devices":1}'):
            self.assertEqual(broker.courier_push_health(),{"enabled":True,"registered_devices":1})
        with patch.object(broker,"sql",return_value='{"token":"must-not-leave"}'):
            self.assertEqual(broker.courier_push_health(),{"available":False})
        with patch.object(broker,"sql",side_effect=RuntimeError("unavailable")):
            self.assertEqual(broker.courier_push_health(),{"available":False})
    def test_replay_and_outbox(self):
        cfg={"repo":"owner/control","repo_id":3,"owner_id":42,"issue":1}
        with tempfile.TemporaryDirectory() as d:
            conn=agent.open_state(Path(d)/"test.db")
            conn.execute("UPDATE meta SET v=? WHERE k='start'",(str(time.time()-10),))
            conn.commit()
            sent=[]
            def api(token,path,payload=None):
                if payload is not None:
                    sent.append(payload)
                    return {}
                if "/comments?" in path:
                    return [comment(),comment(2,user_id=99),comment(3,body="/pitacco-vps shell id")]
                return {"state":"open"}
            with patch.object(agent,"private_repo"),patch.object(agent,"api",side_effect=api),patch.object(agent,"execute",return_value='{"ok":true}') as run:
                agent.process(conn,cfg,"fake")
                agent.process(conn,cfg,"fake")
                self.assertEqual(run.call_count,1)
                self.assertEqual(len(sent),1)
            conn.execute("INSERT INTO commands(id) VALUES(77)")
            conn.commit()
            conn.close()
            conn=agent.open_state(Path(d)/"test.db")
            self.assertIn("unconfirmed",conn.execute("SELECT result FROM commands WHERE id=77").fetchone()[0])
            conn.close()

if __name__=="__main__":
    unittest.main()
