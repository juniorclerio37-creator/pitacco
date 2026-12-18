// A presentation model only. Real release comes from the server registry.
// Authentication is separate from account verification, homologation and activation.
const vaultProviders=new Set(['99entrega','uber-direct','lalamove']);
const releaseProviders=new Set(['99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp']);
export function connectorSetupState(provider,release,vault){
 const id=provider?.id;
 if(!releaseProviders.has(id))return null;
 const known=release?.provider===id&&['connector_ready','production_approved','platform_enabled'].every(k=>typeof release[k]==='boolean');
 const credentialTool=vaultProviders.has(id);
 if(!known)return {label:'Situação não confirmada',tone:'neutral',next:'Consultar situação no servidor',credentialTool};
 if(release.platform_enabled&&release.connector_ready&&release.production_approved)return {label:'Liberado para lojistas',tone:'success',next:'Gerenciar disponibilidade',credentialTool};
 if(release.connector_ready&&release.production_approved)return {label:'Pronto para liberar',tone:'success',next:'Liberar para lojistas',credentialTool};
 if(credentialTool&&vault?.configured===false)return {label:'Credenciais de teste pendentes',tone:'warning',next:'Testar e salvar credenciais',credentialTool};
 if(credentialTool&&vault?.configured===true)return {label:'Credencial de teste cadastrada',tone:'warning',next:'Validar homologação e produção',credentialTool};
 if(credentialTool)return {label:'Configuração de teste',tone:'neutral',next:'Consultar cofre de credenciais',credentialTool};
 if(id==='99food')return {label:'Consultar produção por loja',tone:'neutral',next:'Consultar situação operacional',credentialTool};
 if(id==='ifood-shipping')return {label:'Homologação Shipping',tone:'warning',next:'Conferir autorização e ferramentas existentes',credentialTool};
 return {label:'Validação pendente',tone:'warning',next:'Conferir requisitos do fornecedor',credentialTool};
}

// Intended account ownership, not a claim of a commercially approved connection.
const linkedAccounts=new Set(['ifood','ifood-shipping','99food','99entrega']);
const merchantAccounts=new Set(['uber-direct','lalamove','pagbank','mercado-pago','infinitepay']);
export function integrationAccountModel(id){
 if(id==='99entrega')return {type:'linked',label:'Central + vínculo por loja',detail:'Credenciais de homologação do Pitacco. O vínculo individual e a cobrança por loja dependem da confirmação da 99Entrega.',pending:true};
 if(linkedAccounts.has(id))return {type:'linked',label:'Central + vínculo por loja',detail:'O Pitacco gerencia a integração da plataforma; cada estabelecimento deve autorizar seu vínculo individual.'};
 if(merchantAccounts.has(id))return {type:'merchant',label:'Conta do lojista',detail:'A conta comercial é conectada pelo lojista. Aqui você valida o conector e gerencia a disponibilidade.'};
 if(['asaas','firebase','sendpulse','google-maps','geoapify','sms'].includes(id))return {type:'central',label:'Central do Pitacco',detail:'Configuração da plataforma, independente das contas dos estabelecimentos.'};
 return {type:'pending',label:'Modelo a confirmar',detail:'Confirme os requisitos e o modelo de autorização antes de liberar.'};
}
export function food99ProductionState(row){
 const known=row&&['legacy_enabled','scoped_enabled','eligible_stores'].every(k=>Number.isSafeInteger(row[k])&&row[k]>=0);
 if(!known)return {status:'Produção não consultada',tone:'neutral',action:'Consultar situação',tab:'release',released:false};
 if(row.legacy_enabled+row.scoped_enabled>0)return {status:'Em produção por loja',tone:'success',action:'Gerenciar vínculos',tab:'requests',released:true};
 return {status:'Nenhuma conta habilitada',tone:'warning',action:'Gerenciar vínculos',tab:'requests',released:false};
}
export function integrationCardState(provider,release,vault,linking,food99Status){
 const model=integrationAccountModel(provider.id);
 if(provider.id==='99food')return {...model,...food99ProductionState(food99Status)};
 const setup=connectorSetupState(provider,release,vault);
 const known=release?.provider===provider.id&&['connector_ready','production_approved','platform_enabled'].every(k=>typeof release[k]==='boolean');
 if(provider.id==='ifood')return {...model,status:linking===true?'Vínculos liberados':linking===false?'Vínculos pausados':'Não verificado',tone:linking===true?'success':linking===false?'warning':'neutral',action:'Gerenciar vínculos',tab:'connect',released:linking===true};
 if(known&&release.connector_ready&&release.production_approved&&release.platform_enabled)return {...model,status:'Liberado',tone:'success',action:'Gerenciar liberação',tab:'release',released:true};
 if(known&&release.connector_ready&&release.production_approved)return {...model,status:'Pronto para liberar',tone:'warning',action:'Revisar liberação',tab:'release',released:false};
 if(setup)return {...model,status:setup.label,tone:setup.tone,action:setup.credentialTool&&model.type!=='merchant'&&vault?.configured!==true?'Configurar teste':'Homologar',tab:setup.credentialTool&&model.type!=='merchant'&&vault?.configured!==true?'connect':'validate',released:false};
 return {...model,status:'Situação não verificada',tone:'neutral',action:'Gerenciar',tab:'connect',released:false};
}
