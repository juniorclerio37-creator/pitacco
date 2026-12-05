#!/usr/bin/env python3
"""One-store operator recovery after a confirmed Mercado Pago 400/13253 rejection.
Never sends a payment. Preserves the complete old attempt in a restricted audit table.
Stops unless the server log, original reference search and current ledger agree.
Requires explicit operator consent to archive the rejected attempt."""
import base64
import datetime
import json
import re
import subprocess
import sys
import urllib.parse
import urllib.request
import uuid
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

STORE = "8732707e-e0e4-47af-b930-3e7d2d9042b9"
MERCHANT = "571619548"

def sql(q):
    return subprocess.check_output(["docker","exec","-i","supabase-db","psql","-U","postgres","-d","postgres","-X","-qAt","-v","ON_ERROR_STOP=1"],input=q,text=True).strip()

def require(ok, message):
    if not ok:
        raise SystemExit("BLOQUEADO: "+message)

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):
        return None

def main():
    raw=sql("""SELECT json_build_object(
      'attempt',to_jsonb(a),'revision',v.revision,'key_id',v.key_id,
      'iv',v.iv,'ciphertext',v.ciphertext)
      FROM pitacco_private.mp_production_pix_attempt a
      JOIN pitacco_private.integration_credential_vault v
      ON v.store_id=a.store_id AND v.revision=a.credential_revision
      AND v.provider='mercado-pago' AND v.environment='production' AND v.revoked_at IS NULL
      WHERE a.store_id='"""+STORE+"""' AND a.merchant_user_id='"""+MERCHANT+"""';""")
    require(bool(raw),"tentativa ou credencial original nao localizada")
    data=json.loads(raw)
    a=data["attempt"]
    attempt=str(uuid.UUID(a["id"]))
    require(a["store_id"]==STORE and a["merchant_user_id"]==MERCHANT and a["amount_cents"]==100 and a["dispatch_state"]=="unknown" and a["payment_id"] is None and a["payment_status"] is None and a.get("retry_claimed_at"),"situacao original divergente")
    retry=datetime.datetime.fromisoformat(a["retry_claimed_at"])
    now=datetime.datetime.now(datetime.timezone.utc)
    require(datetime.timedelta(seconds=30)<now-retry<datetime.timedelta(hours=23),"reenvio fora da janela de verificacao")
    require(now-datetime.datetime.fromisoformat(a["claimed_at"])<datetime.timedelta(hours=23),"tentativa anterior fora da janela de pesquisa")
    logs=subprocess.run(["docker","logs","--since",retry.isoformat(),"supabase-edge-functions"],capture_output=True,text=True,check=True)
    found=re.findall(r"\[mp-pix-pilot\] retry ([a-z0-9_]+)",logs.stdout+logs.stderr)
    require(found==["provider_http_400_13253"],"recusa 400/13253 do reenvio nao confirmada de forma inequivoca nos logs")
    print("RECUSA 400/13253 CONFIRMADA NOS LOGS")
    env=dict(x.split("=",1) for x in json.loads(subprocess.check_output(["docker","inspect","-f","{{json .Config.Env}}","supabase-edge-functions"],text=True)) if "=" in x)
    require(data["key_id"]==env["PITACCO_INTEGRATION_MASTER_KEY_ID"],"chave do cofre divergente")
    key=base64.b64decode(env["PITACCO_INTEGRATION_MASTER_KEY"])
    aad=json.dumps(["pitacco-integration-v1","mercado-pago","production",STORE,data["revision"],data["key_id"]],separators=(",",":")).encode()
    c=json.loads(AESGCM(key).decrypt(base64.b64decode(data["iv"]),base64.b64decode(data["ciphertext"]),aad))
    require(c["merchant_user_id"]==MERCHANT and c["live_mode"]=="true" and c["access_token"].startswith("APP_USR-"),"credencial de producao divergente")
    opener=urllib.request.build_opener(NoRedirect())
    q=urllib.parse.urlencode({"external_reference":"pitacco-mp-pilot-"+attempt,"sort":"date_created","criteria":"desc","range":"date_created","begin_date":"NOW-1DAYS","end_date":"NOW","limit":2})
    def check_provider():
        req=urllib.request.Request("https://api.mercadopago.com/v1/payments/search?"+q,headers={"Authorization":"Bearer "+c["access_token"],"Accept":"application/json"},method="GET")
        with opener.open(req,timeout=20) as r:
            require(r.status==200,"consulta nao confirmada")
            body=json.load(r)
        require(body.get("paging",{}).get("total")==0 and body.get("results")==[],"pagamento encontrado ou pesquisa inconclusiva; nenhuma alteracao realizada")
    check_provider()
    print("PAGAMENTOS LOCALIZADOS: 0")
    print("Esta operacao arquiva o registro recusado, preserva seu historico e apenas disponibiliza a geracao manual de um novo Pix de R$ 1,00. Nenhum pagamento sera enviado.")
    with open("/dev/tty","r+") as tty:
        tty.write("Para autorizar o arquivamento da tentativa recusada, digite LIBERAR e pressione Enter: ")
        tty.flush()
        answer=tty.readline().strip()
    require(answer=="LIBERAR","operacao nao autorizada")
    check_provider()
    # Compare complete original row at the time of the transaction, not just the status.
    snapshot=json.dumps(a,separators=(",",":"),ensure_ascii=True).replace("'","''")
    sql("""BEGIN;
      SELECT pg_advisory_xact_lock(51888595,1);
      CREATE TABLE IF NOT EXISTS pitacco_private.mp_production_pix_rejected_archive(
        attempt_id uuid PRIMARY KEY, store_id uuid NOT NULL,
        archived_at timestamptz NOT NULL DEFAULT now(),
        reason text NOT NULL, attempt jsonb NOT NULL);
      ALTER TABLE pitacco_private.mp_production_pix_rejected_archive ENABLE ROW LEVEL SECURITY;
      REVOKE ALL ON pitacco_private.mp_production_pix_rejected_archive FROM public,anon,authenticated,service_role;
      DO $recover$
      DECLARE n integer;
      BEGIN
        INSERT INTO pitacco_private.mp_production_pix_rejected_archive(attempt_id,store_id,reason,attempt)
        SELECT x.id,x.store_id,'confirmed_provider_http_400_13253',to_jsonb(x)
        FROM pitacco_private.mp_production_pix_attempt x
        WHERE x.id='"""+attempt+"""'::uuid AND x.store_id='"""+STORE+"""'::uuid
          AND x.dispatch_state='unknown' AND x.payment_id IS NULL AND x.retry_claimed_at IS NOT NULL
          AND to_jsonb(x)='"""+snapshot+"""'::jsonb FOR UPDATE;
        GET DIAGNOSTICS n=ROW_COUNT;
        IF n<>1 THEN RAISE EXCEPTION 'Tentativa alterada; abortando'; END IF;
        DELETE FROM pitacco_private.mp_production_pix_attempt
        WHERE id='"""+attempt+"""'::uuid AND store_id='"""+STORE+"""'::uuid AND dispatch_state='unknown' AND payment_id IS NULL;
        GET DIAGNOSTICS n=ROW_COUNT;
        IF n<>1 THEN RAISE EXCEPTION 'Arquivamento incompleto; abortando'; END IF;
      END $recover$;
      COMMIT;""")
    print("TENTATIVA RECUSADA ARQUIVADA. BOTAO DISPONIVEL NA PROXIMA ATUALIZACAO DO PAINEL.")
    print("NENHUM PAGAMENTO GERADO POR ESTE SCRIPT.")

if __name__=="__main__":
    try:
        main()
    except Exception as exc:
        # No raw provider responses, credential data, SQL or payer data in terminal output.
        print("BLOQUEADO: "+type(exc).__name__+". Nenhum novo pagamento enviado.",file=sys.stderr)
        sys.exit(1)
