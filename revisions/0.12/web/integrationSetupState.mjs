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
 if(id==='99food')return {label:'Cadastro e webhook pendentes',tone:'warning',next:'Preparar webhook e seguir portal oficial',credentialTool};
 if(id==='ifood-shipping')return {label:'Homologação Shipping',tone:'warning',next:'Conferir autorização e ferramentas existentes',credentialTool};
 return {label:'Validação pendente',tone:'warning',next:'Conferir requisitos do fornecedor',credentialTool};
}
