"""Host-only bound transport for the candidate operational admission RPC.

The legacy adapter is not replaced, and the feature is off unless the private
pilot capability is present. The same per-session payload privacy checks apply.
"""
import base64
import json
import re
from database_adapter import Database, ADMISSION_LOG_SAFE, uid
from verify_event import APP_SHOP_ID

class OperationalDatabase(Database):
    def operational_admission_enabled(self):
        return self.query("SELECT to_jsonb(coalesce((SELECT enabled AND coalesce(to_jsonb(p)->'operational_admission_enabled'='true'::jsonb,false) FROM pitacco_private.food99_production_pilot p WHERE store_id="+uid(APP_SHOP_ID)+"),false) AND to_regprocedure('pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)') IS NOT NULL)") is True

    def admit_operational(self,store,request,digest,timestamp,receipt):
        if store!=APP_SHOP_ID or not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_scope")
        if type(timestamp) is not int or not 0<timestamp<=253402300799:
            raise ValueError("invalid_timestamp")
        uid(store);uid(request)
        if not isinstance(receipt,dict) or receipt.get("provider_operational_verified") is not True or receipt.get("provider_finance_state")!="unreconciled":
            raise ValueError("invalid_operational_receipt")
        raw=json.dumps(receipt,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_receipt")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT pitacco_private.food99_production_admit_operational($1::uuid,$2::uuid,$3::text,$4::bigint,convert_from(decode($5::text,'base64'),'UTF8')::jsonb)\n"
                "\\bind '"+store+"' '"+request+"' '"+digest+"' '"+str(timestamp)+"' '"+payload+"'\n"
                "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
        result=self._execute(script,private_admission=True)
        if result=={"status":"logging_blocked"}:raise RuntimeError("database_payload_logging_not_safe")
        return result
