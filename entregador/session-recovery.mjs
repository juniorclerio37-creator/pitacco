// Only confirmed invalid credentials/session are terminal. HTTP errors and
// uncertain authorization fail closed without deleting the persisted session.
const codeOf=e=>String(e?.code||"").toLowerCase();
export function sessionFailureKind(e){
 const code=codeOf(e),status=Number(e?.status||e?.statusCode||0);
 if(status===429||status>=500||["request_timeout","over_request_rate_limit","unexpected_failure","database_error","hook_timeout","hook_timeout_after_retry"].includes(code)||e?.name==="AuthRetryableFetchError")return "retry";
 if(["session_not_found","session_missing","refresh_token_not_found","invalid_refresh_token","user_banned","user_not_found"].includes(code)||e?.name==="AuthSessionMissingError")return "ended";
 if(code==="courier_access_denied")return "denied";
 if(status===401||code==="bad_jwt"||code==="jwt_expired")return "renew";
 return "retry";
}
export function statusError(status,body){
 // Only an explicit semantic denial from our server may terminate access.
 const error=new Error(typeof body?.error==="string"?body.error:"Não foi possível verificar o acesso.");
 error.status=status;
 if(typeof body?.code==="string")error.code=body.code;
 return error;
}
export function signInFailureMessage(e){
 if(codeOf(e)==="invalid_credentials"||String(e?.message||"").toLowerCase().includes("invalid login credentials"))return "Celular ou senha inválidos. Confira os dados ou solicite uma nova senha à loja.";
 if(codeOf(e)==="user_banned")return "Acesso bloqueado. Entre em contato com a loja.";
 if(Number(e?.status)===429||codeOf(e)==="over_request_rate_limit")return "Muitas tentativas. Aguarde um pouco antes de tentar novamente.";
 return "Não foi possível autenticar agora. Confira a conexão e tente novamente.";
}
// Let Supabase coordinate refresh-token rotation. Only force one renewal per
// recovery episode, never on timeouts or when the network is unavailable.
export async function renewCourierSession(auth,error,alreadyAttempted){
 if(alreadyAttempted||sessionFailureKind(error)!=="renew")return false;
 const {error:renewError}=await auth.refreshSession();
 if(renewError)throw renewError;
 return true;
}

// Keep retrying while the authenticated panel is visible, without flooding the
// backend. The maximum interval is a cap, not a maximum number of attempts.
export function courierRetryDelay(attempt){
 const steps=[1500,3000,6000,12000,30000];
 return steps[Math.min(steps.length-1,Math.max(0,Math.trunc(attempt)||0))];
}
// Only read-only snapshots may be retried after a successful renewal. Never
// replay a payment, pickup, completion or other mutation automatically.
export function createCourierReadRecovery(auth){
 let attempted=false;
 return async function readWithRecovery(read){
  try{const value=await read();attempted=false;return value;}
  catch(error){
   if(attempted||sessionFailureKind(error)!=="renew")throw error;
   attempted=true;
   await renewCourierSession(auth,error,false);
   const value=await read();attempted=false;return value;
  }
 };
}
export function canRecoverNativeGps({available,visible,online,permission,running,inFlight,ending,now,notBefore}){
 return available===true&&visible===true&&online===true&&permission==="granted"&&
  !running&&!inFlight&&!ending&&now>=notBefore;
}
