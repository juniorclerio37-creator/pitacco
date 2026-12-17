"""Local opt-in queue worker. Does not enroll or activate any store."""
import json
import os
import subprocess
import uuid
from authorization_invite import generate_invite, load_secret

CLAIM = "SELECT pitacco_private.marketplace_99food_invite_claim_v2();"

def query(sql):
    # Do not pass signed invitation URLs in command arguments or print SQL/errors.
    # Session-local logging suppression for this private operation only.
    prefix = """SET log_statement='none';
SET log_min_error_statement='panic';
SET log_min_duration_statement=-1;
SET log_duration=off;
SET log_parameter_max_length=0;
SET log_parameter_max_length_on_error=0;
"""
    r = subprocess.run(["docker","exec","-i","supabase-db","psql","-X","-Atq",
        "-U","postgres","-d","postgres","-v","ON_ERROR_STOP=1"], input=prefix+sql+"\n",
        text=True,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=20,check=True)
    return r.stdout.strip()

def run(db=query, generate=None):
    raw = db(CLAIM)
    if not raw or raw=="null":
        return "IDLE"
    row = json.loads(raw)
    connection, claim = (str(uuid.UUID(row[k])) for k in ("connection_id","claim"))
    args = f"'{connection}'::uuid,'{claim}'::uuid,"
    try:
        url, expiry = (generate or (lambda: generate_invite(load_secret())))()
        # SQL metadata is encoded to avoid escaping ambiguities; not logged.
        if len(url)>4096 or type(expiry) is not int:
            raise ValueError("invalid")
        payload = "convert_from(decode('"+url.encode("ascii").hex()+"','hex'),'UTF8'),to_timestamp("+str(expiry)+")"
    except Exception:
        ok = db("SELECT pitacco_private.marketplace_99food_invite_finish_v2("+args+"NULL,NULL);")
        return "PROVIDER_UNCONFIRMED" if ok=="t" else "SUPERSEDED"
    ok = db("SELECT pitacco_private.marketplace_99food_invite_finish_v2("+args+payload+");")
    return "INVITE_DELIVERED" if ok=="t" else "SUPERSEDED"

if __name__=="__main__":
    try:
        if os.geteuid()!=0:
            raise ValueError("root")
        os.umask(0o077)
        print("99FOOD_INVITE_"+run(),flush=True)
    except Exception:
        raise SystemExit("99FOOD_INVITE_WORKER_UNCONFIRMED") from None
