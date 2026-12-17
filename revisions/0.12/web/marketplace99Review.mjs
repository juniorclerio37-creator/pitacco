// Invitation is data, never a credential or an instruction to activate provider runtime.
export function valid99Invitation(value){
 if(typeof value!=='string'||value.length>4096||!/^[\x21-\x7e]+$/.test(value)||value.includes('\\'))return false;
 if(!/^https:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)*\.99app\.com\/.+$/.test(value))return false;
 try{const u=new URL(value);return u.protocol==='https:'&&u.hostname.endsWith('.99app.com')&&!u.username&&!u.password&&!u.port}catch{return false}
}
export function review99State(connection,review){
 if(connection.state==='paused')return 'paused';
 if(connection.state==='authorized')return review?.verified===true&&review?.scope_enabled===true?'active':review?.verified===true?'paused':'authorized';
 if(connection.state==='pending'){
  if(['generating','invite_failed','expired'].includes(review?.review_state))return review.review_state;
  if(review?.review_state==='rejected')return 'rejected';
  if(review?.review_state==='awaiting'&&review.expires_at!=null&&!(Date.parse(review.expires_at)>Date.now()))return 'expired';
  if(review?.review_state==='awaiting'&&valid99Invitation(review.authorization_url))return 'awaiting';
  return 'pending';
 }
 return 'unknown';
}
export const review99Labels={pending:'Em análise',generating:'Preparando autorização',invite_failed:'Preparando autorização',expired:'Convite expirado',awaiting:'Aguardando sua autorização',rejected:'Solicitação recusada',authorized:'Autorização registrada',active:'Conectada',paused:'Pausada',unknown:'Situação não confirmada'};
