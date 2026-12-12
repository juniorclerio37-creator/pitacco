#!/usr/bin/python3
"""Private GitHub command channel; unprivileged, outgoing HTTPS only."""
import datetime as dt
import json
import os
import re
import sqlite3
import subprocess
import time
import urllib.request
import urllib.parse
from pathlib import Path

CONFIG = Path("/etc/pitacco-vps-agent/config.json")
STATE = Path("/var/lib/pitacco-vps-agent")
BROKER = "/usr/local/libexec/pitacco-vps-broker"
API = "https://api.github.com"
SIMPLE = {"health", "99food", "logs", "restart-test", "backup"}
MAX_AGE = 900
UTC = dt.timezone.utc

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

def api(token, path, payload=None):
    if not path.startswith("/") or path.startswith("//"):
        raise ValueError("invalid_path")
    req = urllib.request.Request(API+path,
        data=None if payload is None else json.dumps(payload).encode(),
        headers={"Authorization": "Bearer "+token, "Accept": "application/vnd.github+json",
                 "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "Pitacco-VPS-Agent/1",
                 "Content-Type": "application/json"})
    with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(req,timeout=15) as r:
        raw=r.read(2*1024*1024+1)
        if len(raw)>2*1024*1024:
            raise ValueError("response_limit")
        return json.loads(raw)

def parse(body):
    if not isinstance(body,str) or len(body)>160:
        return None
    a=body.strip().split()
    if len(a)==2 and a[0]=="/pitacco-vps" and a[1] in SIMPLE:
        return {"op":a[1]}
    if len(a)==4 and a[:2]==["/pitacco-vps","job"] and re.fullmatch(r"[a-z][a-z0-9-]{0,47}",a[2]) and re.fullmatch(r"[0-9a-f]{64}",a[3]):
        return {"op":"job","name":a[2],"sha256":a[3]}
    return None

def timestamp(s):
    return dt.datetime.fromisoformat(s.replace("Z","+00:00")).timestamp()

def authorized(c, owner_id, start, now):
    try:
        return (type(c["id"]) is int and c["id"]>0
            and c["user"]["id"]==owner_id and c["user"]["type"]=="User"
            and c["author_association"]=="OWNER"
            and c["created_at"]==c["updated_at"]
            and max(start,now-MAX_AGE)<=timestamp(c["created_at"])<=now+30)
    except (KeyError,ValueError,TypeError,AttributeError):
        return False

def private_repo(token,cfg):
    r=api(token,"/repos/"+cfg["repo"])
    if (r.get("private") is not True or r.get("visibility")!="private"
        or r.get("id")!=cfg["repo_id"] or r.get("owner",{}).get("id")!=cfg["owner_id"]
        or r.get("full_name","").lower()!=cfg["repo"].lower()):
        raise ValueError("private_repo_required")

def execute(req):
    try:
        p=subprocess.run(["/usr/bin/sudo","-n",BROKER],input=json.dumps(req),
            text=True,capture_output=True,timeout=940,check=False)
        if len(p.stdout)>16000:
            raise ValueError("output_limit")
        result=json.loads(p.stdout)
        if not isinstance(result,dict) or type(result.get("ok")) is not bool:
            raise ValueError("invalid_result")
        return json.dumps(result,ensure_ascii=True,sort_keys=True)
    except Exception:
        return '{"ok":false,"error":"execution_unconfirmed_do_not_retry_blindly"}'

def open_state(path):
    conn=sqlite3.connect(path)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=FULL")
    conn.execute("CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)")
    conn.execute("CREATE TABLE IF NOT EXISTS commands (id INTEGER PRIMARY KEY, result TEXT, posted INTEGER NOT NULL DEFAULT 0)")
    conn.execute("INSERT OR IGNORE INTO meta VALUES ('start',?)",(str(time.time()),))
    # A crash after reserving a command never causes it to run again.
    conn.execute("UPDATE commands SET result=? WHERE result IS NULL",
        ('{"ok":false,"error":"previous_execution_unconfirmed_do_not_retry_blindly"}',))
    conn.commit()
    return conn

def process(conn,cfg,token):
    private_repo(token,cfg)
    root="/repos/"+cfg["repo"]+"/issues/"+str(cfg["issue"])
    now=time.time()
    start=float(conn.execute("SELECT v FROM meta WHERE k='start'").fetchone()[0])
    since=dt.datetime.fromtimestamp(max(start,now-MAX_AGE),UTC).isoformat()
    for page in range(1,11):
        q=urllib.parse.urlencode({"since":since,"per_page":100,"page":page})
        rows=api(token,root+"/comments?"+q)
        if not isinstance(rows,list):
            raise ValueError("invalid_comments")
        for c in rows:
            req=parse(c.get("body"))
            if not req or not authorized(c,cfg["owner_id"],start,time.time()):
                continue
            # Recheck privacy and issue state before every privileged action.
            private_repo(token,cfg)
            issue=api(token,root)
            if issue.get("state")!="open" or "pull_request" in issue:
                raise ValueError("issue_not_open")
            cur=conn.execute("INSERT OR IGNORE INTO commands(id) VALUES(?)",(c["id"],))
            conn.commit()
            if cur.rowcount!=1:
                continue
            result=execute(req)
            conn.execute("UPDATE commands SET result=? WHERE id=?",(result,c["id"]))
            conn.commit()
        if len(rows)<100:
            break
    for cid,result in conn.execute("SELECT id,result FROM commands WHERE posted=0 AND result IS NOT NULL ORDER BY id LIMIT 10").fetchall():
        private_repo(token,cfg)
        # Results contain structured, allowlisted metrics only; no raw logs.
        body="Pitacco VPS Agent v1 — request "+str(cid)+"\n\n"+chr(96)*3+"json\n"+result+"\n"+chr(96)*3
        api(token,root+"/comments",{"body":body})
        conn.execute("UPDATE commands SET posted=1 WHERE id=?",(cid,))
        conn.commit()

def main():
    os.umask(0o077)
    cfg=json.loads(CONFIG.read_text())
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+",cfg["repo"]) or any(type(cfg[k]) is not int or cfg[k]<=0 for k in ("repo_id","owner_id","issue")):
        raise ValueError("invalid_config")
    token=(Path(os.environ["CREDENTIALS_DIRECTORY"])/"github-token").read_text().strip()
    if not token.startswith("github_pat_") or any(c.isspace() for c in token):
        raise ValueError("fine_grained_token_required")
    conn=open_state(STATE/"state.sqlite3")
    while True:
        try:
            process(conn,cfg,token)
            print("PITACCO_AGENT_POLL_OK",flush=True)
            time.sleep(15)
        except Exception:
            # No exception strings, URLs, tokens or remote contents in logs.
            print("PITACCO_AGENT_POLL_FAILED",flush=True)
            time.sleep(60)

if __name__=="__main__":
    main()
