// Read-only evidence, never infer commercial approval from a test event.
export const mpSteps=Object.freeze([
 ['credentials','Credenciais Sandbox cadastradas e token validado no cadastro'],
 ['webhook','Recebimento de webhook com assinatura verificada'],
 ['oauth','Autorização OAuth da loja de teste'],
 ['refresh','Renovação do token do lojista'],
 ['pix','Criação do Pix e QR Code'],
 ['pix-confirm','Confirmação do Pix e conciliação por webhook'],
 ['card-approved','Cartão de teste aprovado'],
 ['card-rejected','Cartão de teste recusado'],
 ['refund','Cancelamento e estorno'],
 ['reconciliation','Conciliação de valores e tarifas']
]);
export function mpHomologationEvidence({vault,webhook,oauth}={}){
 const validVault=vault?.environment==='sandbox'&&vault?.configured===true&&Number.isSafeInteger(vault.revision)&&vault.revision>0;
 const signed=webhook?.payment_confirmation===false&&Array.isArray(webhook.recent)?webhook.recent.filter(e=>e?.state==='signature_verified'&&typeof e.received_at==='string'&&Number.isFinite(Date.parse(e.received_at))):[];
 const linked=oauth?.environment==='sandbox'&&oauth?.configured===true&&oauth?.connected===true&&oauth?.payments_enabled===false&&oauth?.split_enabled===false;
 return mpSteps.map(([id,title])=>({id,title,state:id==='credentials'?(validVault?'verified':vault?'pending':'unknown'):id==='webhook'?(signed.length?'verified':webhook?'pending':'unknown'):id==='oauth'?(linked?'verified':oauth?'pending':'unknown'):'not-implemented',...(id==='webhook'&&signed.length?{at:signed[0].received_at}:{}),...(id==='credentials'&&validVault?{revision:vault.revision}:{})}));
}
