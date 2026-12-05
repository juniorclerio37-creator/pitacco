// Server-only helpers. No order mutation, no payment creation, no automatic release.
export async function probeMercadoPagoToken(token,{fetcher=fetch}={}){
 if(typeof token!=='string'||!token.length||token.length>1024||/\s/.test(token))throw Error('invalid_token');
 const response=await fetcher('https://api.mercadopago.com/v1/payment_methods',{method:'GET',headers:{authorization:'Bearer '+token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!response.ok)throw Error('authentication_unconfirmed');
 const methods=await response.json();
 if(!Array.isArray(methods)||!methods.length||methods.some(m=>typeof m?.id!=='string'||typeof m?.payment_type_id!=='string'))throw Error('invalid_response');
 const active=methods.filter(m=>m.status==='active');
 return {token_authenticated:true,pix_available:active.some(m=>m.id==='pix'),credit_card_available:active.some(m=>m.payment_type_id==='credit_card'),debit_card_available:active.some(m=>m.payment_type_id==='debit_card'),oauth_verified:false,environment_verified:false,homologated:false};
}
// Strict payment-notification verifier. Other topics require their own resource checks.
// The body is NOT authenticated by this signature. Never settle from body fields.
export async function verifyMercadoPagoPaymentSignature({dataId,requestId,signature,secret}){
 if(typeof dataId!=='string'||!/^\d{1,30}$/.test(dataId)||typeof requestId!=='string'||!/^[A-Za-z0-9._-]{1,128}$/.test(requestId)||typeof signature!=='string'||signature.length>512||typeof secret!=='string'||!secret.length||secret.length>1024)return false;
 const parts=signature.split(',').map(p=>p.trim());
 if(parts.length!==2)return false;
 const ts=parts.filter(p=>/^ts=\d{10,13}$/.test(p));
 const v1=parts.filter(p=>/^v1=[0-9a-fA-F]{64}$/.test(p));
 if(ts.length!==1||v1.length!==1)return false;
 const manifest='id:'+dataId+';request-id:'+requestId+';ts:'+ts[0].slice(3)+';';
 const bytes=Uint8Array.from(v1[0].slice(3).match(/../g),s=>parseInt(s,16));
 const encoder=new TextEncoder();
 const key=await crypto.subtle.importKey('raw',encoder.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['verify']);
 return crypto.subtle.verify('HMAC',key,bytes,encoder.encode(manifest));
}
