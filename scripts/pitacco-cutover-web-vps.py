#!/usr/bin/env python3
"""Closed-store cutover. Never restore an old dump over newer VPS migrations.
Business data must match before traffic moves. Payments/jobs remain paused.
Run on the Pitacco VPS, not on the PULSO stack.
"""
import getpass
import hashlib
import json
import os
import re
import subprocess as sp
import sys
import time
import urllib.request as ur
from pathlib import Path

os.umask(0o077)
BASE = Path("/root/pitacco-migration")
os.chdir("/opt/pitacco-supabase")
DC = ["docker", "compose", "exec", "-T", "db"]
CONN = ("host=aws-1-us-west-2.pooler.supabase.com port=5432 "
        "user=postgres.mdevzehqcpcgxspwbiyz dbname=postgres "
        "sslmode=verify-full sslrootcert=/tmp/supabase-ca.crt "
        "connect_timeout=15 application_name=pitacco_cutover")
ACCOUNT = "f6dc4301a05e5b950e9766e68354f1ac"
OLD = {"pitacco":"185330b6-2ef0-4f04-bcb6-89e7a2f21819",
       "pitacco-admin":"dac27394-a6ff-4f97-b9df-689582d0c8f3",
       "pitacco-entregador":"2b8efa36-3e0e-4e80-ab57-19b159e4683f"}
NEW = {"pitacco-admin":"ad281651-16ea-49e0-9d8c-92af87013650",
       "pitacco-entregador":"bb1f16ae-4943-4fcf-94be-26e8ca054f8f",
       "pitacco":"5ee0fe03-ad8f-4dc2-84ae-521b9074e18b"}
JOBS = {"pitacco-webpush-every-minute","pitacco-operational-incidents-every-2min",
        "pitacco-commercial-billing-every-10min","pitacco-geographic-auto-dispatch",
        "pitacco-control-database-health","pitacco-ifood-orders",
        "pitacco-courier-push","pitacco-ifood-central-check"}
RECONCILABLE = {"pitacco_private.control_observations",
                "pitacco_private.control_plan_observed",
                "pitacco_private.ifood_merchants",
                "pitacco_private.ifood_shipping_test_poll_log"}
GUARD = "pitacco_cutover_guard"
TRIGGER = "pitacco_cutover_readonly"

def require(ok, message):
    if not ok:
        raise RuntimeError(message)

def local(q):
    return sp.check_output(DC+["psql","-X","-qAt","-U","postgres","-d","postgres",
                              "-v","ON_ERROR_STOP=1","-f","-"],input=q,text=True).strip()

def source(q):
    command = ('IFS= read -r PGPASSWORD; export PGPASSWORD; '
               'exec psql -X -qAt -w -v ON_ERROR_STOP=1 -d "$1" -f -')
    return sp.check_output(DC+["sh","-c",command,"sh",CONN],
                           input=password+"\n"+q,text=True).strip()

def cf(path, body=None):
    url="https://api.cloudflare.com/client/v4/accounts/"+ACCOUNT+"/workers/scripts/"+path
    request=ur.Request(url, headers={"Authorization":"Bearer "+token,
                                    "Content-Type":"application/json",
                                    "User-Agent":"Pitacco-Cutover/1.0"},
                       data=None if body is None else json.dumps(body).encode())
    with ur.urlopen(request,timeout=45) as response:
        result=json.load(response)
    require(result.get("success"),"Cloudflare recusou a operacao")
    return result["result"]

def active(name):
    d=cf(name+"/deployments")
    d=d["deployments"] if isinstance(d,dict) else d
    return d[0]["versions"]

def exact(name, version):
    return active(name)==[{"version_id":version,"percentage":100}]

def ident(s):
    return '"'+s.replace('"','""')+'"'

def lit(s):
    return "'"+s.replace("'","''")+"'"

def table(key):
    return ".".join(map(ident,key.split(".")))

def inventory(db):
    return json.loads(db("""
    SELECT coalesce(jsonb_object_agg(k,cols),'{}')
    FROM (
      SELECT t.table_schema||'.'||t.table_name k,
             jsonb_agg(c.column_name ORDER BY c.ordinal_position) cols
      FROM information_schema.tables t JOIN information_schema.columns c
      ON (c.table_schema,c.table_name)=(t.table_schema,t.table_name)
      WHERE t.table_type='BASE TABLE' AND
        (t.table_schema IN ('public','pitacco_private') OR
         (t.table_schema,t.table_name) IN
          (('auth','users'),('auth','identities'),('auth','mfa_factors'),
           ('storage','objects')))
      GROUP BY 1
    ) x;
    """))

LOG_TABLE="pitacco_private.ifood_shipping_test_poll_log"

def log_rows(db):
    rows=json.loads(db("SET TIME ZONE 'UTC'; SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY id),'[]') FROM "+LOG_TABLE+" t;"))
    result={r["id"]:r for r in rows}
    require(len(rows)==len(result),"Chave duplicada no historico")
    return result

def compare(log_snapshot=None):
    a,b=inventory(source),inventory(local)
    business=sorted(k for k in a if k.startswith(("public.","pitacco_private.")))
    require(len(business)>=150,"Inventario da origem incompleto")
    specs={k:a[k] for k in business}
    specs["auth.users"]=["id","email","phone","encrypted_password","raw_app_meta_data",
                         "raw_user_meta_data","email_confirmed_at","phone_confirmed_at",
                         "banned_until","deleted_at"]
    specs["auth.identities"]=["id","user_id","provider","provider_id","identity_data"]
    specs["auth.mfa_factors"]=[c for c in a.get("auth.mfa_factors",[])
                              if c not in ("updated_at","last_challenged_at")]
    specs["storage.objects"]=["bucket_id","name"]
    terms=[]
    for key,cols in specs.items():
        require(cols and key in b and set(cols)<=set(a[key]) and set(cols)<=set(b[key]),
                "Colunas incompativeis: "+key)
        if key=="public.store_customer_branding":
            cols=[c for c in cols if c!="updated_at"]
            row="replace(to_jsonb(t)::text,'https://mdevzehqcpcgxspwbiyz.supabase.co','https://api.pitacco.com.br')"
        else:
            row="to_jsonb(t)::text"
        projection=",".join(map(ident,cols))
        terms.append("SELECT "+lit(key)+",count(*)::text,"
                     "md5(coalesce(string_agg(md5("+row+"),'' ORDER BY md5("+row+")),'')) "
                     "FROM (SELECT "+projection+" FROM "+table(key)+") t")
    query="BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SET LOCAL TIME ZONE 'UTC'; "+\
          " UNION ALL ".join(terms)+" ORDER BY 1; COMMIT;"
    def hashes(db):
        return {line.split("|")[0]:line.split("|")[1:] for line in db(query).splitlines()}
    x,y=hashes(source),hashes(local)
    require(set(x)==set(specs)==set(y),"Comparacao incompleta")
    diff=[k for k in specs if x[k]!=y[k]]
    if log_snapshot is not None:
        source_rows,expected_union=log_snapshot
        require(log_rows(source)==source_rows,"Historico da origem mudou apos bloqueio")
        require(log_rows(local)==expected_union,"Historico consolidado da VPS nao confere")
        require(all(expected_union.get(k)==v for k,v in source_rows.items()),
                "Historico da origem incompleto na VPS")
        if LOG_TABLE in diff:
            diff.remove(LOG_TABLE)
        print("Historico homologacao: uniao verificada | Origem:",len(source_rows),
              "| VPS:",len(expected_union),"| Exclusivos preservados:",len(expected_union)-len(source_rows),flush=True)
    print("Tabelas comparadas:",len(specs),"| Divergencias nao reconciliadas:",len(diff),flush=True)
    for k in diff:
        print("REVISAR:",k,"Nuvem:",x[k][0],"VPS:",y[k][0],flush=True)
    return business,diff

def reuse_verified_backups(directory):
    for prev in sorted(BASE.glob("cutover-*"), reverse=True):
        if prev == directory or not prev.is_dir():
            continue
        valid=True
        for label in ("nuvem-antes","vps-antes"):
            p=prev/(label+".dump")
            checksum=prev/(label+".sha256")
            if not p.is_file() or not checksum.is_file() or p.stat().st_size==0 or time.time()-p.stat().st_mtime>7200:
                valid=False
                break
            with p.open("rb") as f:
                digest=hashlib.file_digest(f,"sha256").hexdigest()
            if digest != checksum.read_text().split()[0]:
                valid=False
                break
        if valid:
            (directory/"backups-anteriores.txt").write_text(str(prev)+"\n")
            print("Backups integrais anteriores verificados:",prev,flush=True)
            return
    backup(directory,"nuvem-antes",True)
    backup(directory,"vps-antes")

def reconcile_after_freeze(directory):
    merchants="pitacco_private.ifood_merchants"
    stable=("SELECT coalesce(jsonb_agg(jsonb_build_object("
            "'merchant_id',merchant_id,'store_id',store_id,'test_only',test_only,"
            "'enabled',enabled,'credential_hash',md5(credential)) ORDER BY merchant_id),'[]') "
            "FROM "+merchants+";")
    require(json.loads(source(stable))==json.loads(local(stable)),
            "Vinculos ou credenciais iFood diferentes: revisar sem sobrescrever")
    require(source("SELECT count(*) FROM "+merchants+" WHERE poll_lease IS NOT NULL;")=="0",
            "Consulta iFood em andamento na origem")
    require(local("SELECT count(*) FROM "+merchants+" WHERE poll_lease IS NOT NULL;")=="0",
            "Consulta iFood em andamento na VPS")
    definitions=[
        ("control_observations",["service","status","observed_at","expires_at","source","summary"],"service"),
        ("control_plan_observed",["store_id","plan_code","paid","seen_free","observed_at"],"store_id"),
        ("ifood_merchants",["merchant_id","poll_after","poll_lease","last_poll_ok"],"merchant_id"),
        ("ifood_shipping_test_poll_log",["id","merchant_id","checked_at","http","events","acknowledged","ok"],"id"),
    ]
    statements=["BEGIN;","SET LOCAL lock_timeout='5s';","SET LOCAL statement_timeout='90s';",
                "SET LOCAL standard_conforming_strings=on;","SET LOCAL TIME ZONE 'UTC';"]
    log_snapshot=None
    for name,cols,pk in definitions:
        target="pitacco_private."+name
        colsql=",".join(map(ident,cols))
        query=("SET TIME ZONE 'UTC'; SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]') FROM (SELECT "+
               colsql+" FROM "+target+" ORDER BY "+ident(pk)+") t;")
        rows=json.loads(source(query))
        before=json.loads(local(query))
        (directory/(name+"-origem.json")).write_text(json.dumps(rows,ensure_ascii=False))
        (directory/(name+"-vps-antes.json")).write_text(json.dumps(before,ensure_ascii=False))
        old={x[pk]:x for x in before}
        fresh={x[pk]:x for x in rows}
        require(len(old)==len(before) and len(fresh)==len(rows),"Chave duplicada: "+name)
        if name!="ifood_shipping_test_poll_log":
            require(set(old)<=set(fresh),"Registros exclusivos da VPS: "+name)
        if name=="ifood_merchants":
            require(set(old)==set(fresh),"Vinculos iFood diferentes")
        if name=="ifood_shipping_test_poll_log":
            require(all(old[k]==fresh[k] for k in old.keys() & fresh.keys()),
                    "Conflito no mesmo ID do historico iFood; nenhum registro sobrescrito")
            expected_union={**old,**fresh}
            log_snapshot=(fresh,expected_union)
            payload=[v for k,v in fresh.items() if k not in old]
            print("Historico exclusivo da VPS preservado:",len(old.keys()-fresh.keys()),flush=True)
        else:
            payload=[v for k,v in fresh.items() if old.get(k)!=v]
        print(name,":",len(payload),"registros para sincronizar",flush=True)
        if not payload:
            continue
        js=lit(json.dumps(payload,ensure_ascii=False,separators=(",",":")))+"::jsonb"
        records="jsonb_populate_recordset(NULL::"+target+","+js+")"
        if name=="ifood_merchants":
            assignments=",".join(ident(c)+"=r."+ident(c) for c in cols if c!=pk)
            statements.append("UPDATE "+target+" t SET "+assignments+" FROM "+records+
                              " r WHERE t.merchant_id=r.merchant_id;")
        else:
            overriding=" OVERRIDING SYSTEM VALUE" if name=="ifood_shipping_test_poll_log" else ""
            conflict=""
            if name!="ifood_shipping_test_poll_log":
                conflict=" ON CONFLICT ("+ident(pk)+") DO UPDATE SET "+",".join(
                    ident(c)+"=EXCLUDED."+ident(c) for c in cols if c!=pk)
            statements.append("INSERT INTO "+target+" ("+colsql+")"+overriding+
                              " SELECT "+colsql+" FROM "+records+conflict+";")
        if name=="ifood_shipping_test_poll_log":
            statements.append("SELECT setval(pg_get_serial_sequence("+lit(target)+",'id'),"+
                              "greatest((SELECT max(id) FROM "+target+"),"+
                              "pg_sequence_last_value(pg_get_serial_sequence("+lit(target)+",'id')::regclass)),true);")
    statements.append("COMMIT;")
    local("\n".join(statements))
    print("Sincronizacao restrita concluida; credenciais preservadas.",flush=True)
    require(log_snapshot is not None,"Historico nao verificado")
    return log_snapshot

def backup(directory, label, cloud=False):
    p=directory/(label+".dump")
    with p.open("wb") as f:
        if cloud:
            cmd='IFS= read -r PGPASSWORD; export PGPASSWORD; exec pg_dump -w -Fc -Z 1 --lock-wait-timeout=10s -d "$1"'
            sp.run(DC+["sh","-c",cmd,"sh",CONN],input=password+"\n",text=True,stdout=f,check=True,timeout=900)
        else:
            sp.run(DC+["pg_dump","-U","postgres","-d","postgres","-Fc"],stdout=f,check=True,timeout=900)
    require(p.stat().st_size>0,"Backup vazio")
    with p.open("rb") as f:
        sp.run(DC+["pg_restore","-l"],stdin=f,stdout=sp.DEVNULL,check=True)
    digest=hashlib.file_digest(p.open("rb"),"sha256").hexdigest()
    (directory/(label+".sha256")).write_text(digest+"  "+p.name+"\n")
    print("Backup verificado:",label,flush=True)

def check_route(name, origin, method="OPTIONS", data=None):
    args=["curl","-sS","--max-time","25","-o","/dev/null","-w","%{http_code}",
          "-H","Origin: "+origin]
    if method=="OPTIONS":
        args+=["-X","OPTIONS","-H","Access-Control-Request-Method: POST",
               "-H","Access-Control-Request-Headers: apikey,content-type"]
    else:
        args+=["-H","apikey: "+pub,"-H","Content-Type: application/json","--data",json.dumps(data or {})]
    status=sp.check_output(args+["https://api.pitacco.com.br/functions/v1/"+name],text=True)
    print(name,method,status,flush=True)
    require(status in (("200","204") if method=="OPTIONS" else ("401","403")),
            "Rota nao validada: "+name)

def main():
    global password,token,pub
    print("=== VIRADA WEB PITACCO ===",flush=True)
    require(local("SELECT count(*) FROM cron.job WHERE active;")=="0","Cron da VPS ativo")
    require(local("SELECT count(*) FROM public.deliveries WHERE status NOT IN ('entregue','cancelada');")=="0",
            "Entrega em andamento na VPS")
    for f in ("frontend-release.sha256","pitacco-courier-web-release.sha256"):
        sp.run(["sha256sum","-c",str(BASE/f)],check=True)
    sp.run(["docker","compose","cp",str(BASE/"prod-ca-2021.crt"),"db:/tmp/supabase-ca.crt"],check=True)
    password=getpass.getpass("Senha do banco Supabase Cloud: ")
    require(bool(password),"Senha nao informada")
    token=os.environ.get("CLOUDFLARE_API_TOKEN") or getpass.getpass("Token API Cloudflare Workers: ")
    require(bool(token),"Token nao informado")
    for name,version in OLD.items():
        require(exact(name,version),"Versao em producao mudou: "+name)
        require(cf(name+"/subdomain").get("previews_enabled") is False,"Preview ativo: "+name)
        require(cf(name+"/versions/"+NEW[name]).get("id")==NEW[name],"Versao nova nao localizada")
    pub=sp.check_output(["docker","compose","exec","-T","api-gw","printenv","SUPABASE_PUBLISHABLE_KEY"],text=True).strip()
    require(pub.startswith("sb_publishable_"),"Chave publica ausente")
    for name,origin in [("platform-owner-login","https://admin.pitacco.com.br"),
                        ("pitacco-courier-access","https://entregador.pitacco.com.br"),
                        ("delivery-quote","https://pitacco.com.br"),
                        ("menu-import","https://app.pitacco.com.br")]:
        check_route(name,origin)
        if name!="delivery-quote":
            check_route(name,origin,"POST")
    require(source("SELECT count(*) FROM public.deliveries WHERE status NOT IN ('entregue','cancelada');")=="0",
            "Entrega em andamento na nuvem")
    require(source("SELECT count(*) FROM pg_namespace WHERE nspname="+lit(GUARD)+";")=="0",
            "Ja existe bloqueio de virada: revisar antes de repetir")
    jobs=json.loads(source("SELECT coalesce(jsonb_agg(jsonb_build_object('id',jobid,'name',jobname)),'[]') FROM cron.job WHERE active;"))
    require({j["name"] for j in jobs}==JOBS and len(jobs)==len(JOBS),"Cron da origem mudou")
    directory=BASE/("cutover-"+time.strftime("%Y%m%d-%H%M%S"))
    directory.mkdir(mode=0o700)
    reuse_verified_backups(directory)
    business,diff=compare()
    require(set(diff)<=RECONCILABLE,"Divergencia fora das quatro tabelas autorizadas; nenhuma publicacao.")
    jobids=[int(j["id"]) for j in jobs]
    disable="\n".join("SELECT cron.alter_job("+str(j)+",active := false);" for j in jobids)
    enable="\n".join("SELECT cron.alter_job("+str(j)+",active := true);" for j in jobids)
    begin="BEGIN; SET LOCAL lock_timeout='5s'; SET LOCAL statement_timeout='60s';\n"
    freeze=begin+disable+"\nCREATE SCHEMA "+GUARD+";\n"+\
       "REVOKE ALL ON SCHEMA "+GUARD+" FROM PUBLIC;\n"+\
       "CREATE FUNCTION "+GUARD+".reject_write() RETURNS trigger LANGUAGE plpgsql AS $guard$ "+\
       "BEGIN RAISE EXCEPTION 'Pitacco em migracao; utilize a nova infraestrutura' USING ERRCODE='55000'; RETURN NULL; END; $guard$;\n"+\
       "REVOKE ALL ON FUNCTION "+GUARD+".reject_write() FROM PUBLIC;\n"
    thaw=begin
    for key in business:
        freeze+="CREATE TRIGGER "+TRIGGER+" BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON "+table(key)+\
                " FOR EACH STATEMENT EXECUTE FUNCTION "+GUARD+".reject_write();\n"
        thaw+="DROP TRIGGER IF EXISTS "+TRIGGER+" ON "+table(key)+";\n"
    freeze+="COMMIT;"
    thaw+="DROP FUNCTION IF EXISTS "+GUARD+".reject_write();\nDROP SCHEMA IF EXISTS "+GUARD+";\n"+enable+"\nCOMMIT;"
    (directory/"restaurar-origem.sql").write_text(thaw)
    menus=json.loads(local("SELECT coalesce(jsonb_agg(jsonb_build_object('id',store_id,'enabled',enabled)),'[]') FROM public.public_menu_settings;"))
    require(bool(menus),"Menu da VPS ausente")
    restore_menus=begin
    for m in menus:
        require(re.fullmatch(r"[0-9a-f-]{36}",m["id"]) and type(m["enabled"]) is bool,"Menu invalido")
        restore_menus+="UPDATE public.public_menu_settings SET enabled="+str(m["enabled"]).lower()+\
                       " WHERE store_id="+lit(m["id"])+"::uuid;\n"
    restore_menus+="COMMIT;"
    (directory/"restaurar-menus-vps.sql").write_text(restore_menus)
    (directory/"workers.json").write_text(json.dumps({"old":OLD,"new":NEW},indent=2))
    print("=== BLOQUEIO REVERSIVEL DA ORIGEM ===",flush=True)
    attempted=False
    menu_attempted=False
    deploying=False
    try:
        attempted=True
        source(freeze)
        require(source("SELECT count(*) FROM cron.job WHERE active;")=="0","Cron antigo ainda ativo")
        require(source("SELECT count(*) FROM pg_trigger WHERE tgname="+lit(TRIGGER)+" AND NOT tgisinternal;")==str(len(business)),
                "Bloqueio incompleto")
        require(source("SELECT count(*) FROM public.deliveries WHERE status NOT IN ('entregue','cancelada');")=="0","Nova entrega na origem")
        _,diff=compare()
        require(set(diff)<=RECONCILABLE,"Dados operacionais mudaram antes do bloqueio")
        if diff:
            log_snapshot=reconcile_after_freeze(directory)
            _,diff=compare(log_snapshot)
        require(not diff,"Divergencias restantes; publicacao bloqueada")
        menu_attempted=True
        local(begin+"UPDATE public.public_menu_settings SET enabled=false WHERE enabled; COMMIT;")
        require(local("SELECT count(*) FROM public.public_menu_settings WHERE enabled;")=="0","Menu ainda aberto")
        require(local("SELECT count(*) FROM cron.job WHERE active;")=="0","Cron local ativo")
        print("=== ATIVAR TRES WORKERS ===",flush=True)
        for name,version in OLD.items():
            require(exact(name,version),"Producao alterada durante a preparacao")
        for name,version in NEW.items():
            deploying=True
            cf(name+"/deployments",{"strategy":"percentage","versions":[{"version_id":version,"percentage":100}],
                                   "annotations":{"workers/message":"Pitacco VPS: virada web em manutencao"}})
            require(exact(name,version),"Confirmacao do deploy falhou: "+name)
            print(name,": VPS ativa",flush=True)
        print("=== WEB MIGRADA EM MANUTENCAO ===",flush=True)
        print("Origem bloqueada para gravacoes operacionais; cron antigo e novo desativados.")
        print("Cardapios temporariamente desabilitados. NAO reabrir antes de validar login, webhooks e aplicativos.")
        print("Arquivos de contingencia:",directory)
    except BaseException:
        if deploying:
            print("ATENCAO: deploy iniciado. Nao reative a origem automaticamente; preservar manutencao.")
            print("Conferir os Workers e dados gravados antes de qualquer retorno.")
        else:
            if menu_attempted:
                try:
                    local(restore_menus)
                    print("Menus da VPS restaurados.")
                except Exception:
                    print("REVISAR restauracao dos menus:",directory)
            if attempted:
                try:
                    if source("SELECT count(*) FROM pg_namespace WHERE nspname="+lit(GUARD)+";")=="1":
                        source(thaw)
                        print("Origem restaurada.")
                except Exception:
                    print("REVISAR restauracao da origem:",directory)
        raise

if __name__=="__main__":
    try:
        main()
    except Exception as e:
        print("VIRADA INTERROMPIDA:",str(e),file=sys.stderr)
        sys.exit(1)
