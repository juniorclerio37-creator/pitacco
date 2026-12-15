import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {sessionFailureKind,statusError,signInFailureMessage,renewCourierSession} from "./session-recovery.mjs";
test("timeouts, network, server errors, rate limit, ambiguous rotation and unknown 403 preserve session",()=>{
 for(const e of [new TypeError("Failed to fetch"),{name:"AuthRetryableFetchError"},{status:504},{status:429},{status:503,code:"session_not_found"},{code:"refresh_token_already_used"},statusError(403,{error:"Acesso ainda não configurado"})])assert.equal(sessionFailureKind(e),"retry");
});
test("only explicit revocation or denial is terminal; 401 alone can renew",()=>{
 for(const code of ["session_not_found","refresh_token_not_found","invalid_refresh_token","user_banned","user_not_found"])assert.equal(sessionFailureKind({code}),"ended");
 assert.equal(sessionFailureKind(statusError(403,{code:"courier_access_denied"})),"denied");
 assert.equal(sessionFailureKind(statusError(401,{})),"renew");
 assert.equal(sessionFailureKind({code:"jwt_expired"}),"renew");
});
test("invalid password and network failure produce distinct safe messages",()=>{
 assert.match(signInFailureMessage({code:"invalid_credentials"}),/Celular ou senha inválidos/);
 assert.doesNotMatch(signInFailureMessage({status:503}),/senha inválidos/);
 assert.match(signInFailureMessage({status:429}),/Muitas tentativas/);
});
test("renew only on eligible token failures, not every request failure",async()=>{
 let calls=0;const auth={refreshSession:async()=>{calls++;return {error:null}}};
 assert.equal(await renewCourierSession(auth,{status:503},false),false);
 assert.equal(await renewCourierSession(auth,{status:401},true),false);
 assert.equal(await renewCourierSession(auth,{status:401},false),true);
 assert.equal(calls,1);
 await assert.rejects(()=>renewCourierSession({refreshSession:async()=>({error:Error("offline")})},{status:401},false),/offline/);
});
test("both entry points preserve session on temporary errors and retain server checks",()=>{
 for(const file of ["acesso.html","painel.html"]){
  const html=readFileSync(new URL("./"+file,import.meta.url),"utf8");
  assert.match(html,/if\(sessionError\)throw sessionError/);
  assert.match(html,/if\(readyResult.error\)throw readyResult.error/);
  assert.match(html,/if\(readyResult.data!==true\)throw/);
  assert.match(html,/if\(kind==="ended"\|\|kind==="denied"\)\{/);
  assert.match(html,/renewCourierSession\(sb.auth,err,false\)/);
  assert.match(html,/addEventListener\("online"/);
 }
 const backend=readFileSync(new URL("../supabase/functions/pitacco-courier-access/index.ts",import.meta.url),"utf8");
 assert.match(backend,/if \(error\) return \[503,\{error:"Não foi possível consultar o estado do acesso"\}\]/);
 assert.match(backend,/code:"courier_access_denied"/);
});
