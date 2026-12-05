// Public onboarding metadata. No secrets, activation flags or inferred provider approvals.
const step=(title,owner,description)=>({title,owner,description});
const portal=(description)=>step('Cadastro no fornecedor','Você / fornecedor',description);
const credentials=(description)=>step('Credenciais','Pitacco / você',description);
const webhook=(description)=>step('Webhook','Pitacco / você',description);
const validate=step('Validar conexão e eventos','Pitacco','Testar autenticação e verificar eventos autênticos; nenhum pedido, pagamento ou entrega real será criado como teste de credenciais.');
const approve=step('Homologação e produção','Fornecedor / você','Executar os cenários de teste exigidos e obter aprovação oficial antes de liberar para as lojas.');
const callback=step('Retorno OAuth','Pitacco / você','Configurar o endereço de redirecionamento exigido pelo produto; a rota precisa estar validada antes do uso.');
export const onboarding={
 '99food':{webhook:true,webhookFirst:true,docs:'https://developer-food.99app.com/pt-BR/home',steps:[
 webhook('Obter um endereço HTTPS antes do cadastro do aplicativo. A validação específica exigida pelo portal ainda precisa ser confirmada.'),
 portal('Cole a URL no portal e conclua o cadastro. Confira se há uma verificação adicional obrigatória.'),
 credentials('Informe os campos emitidos pelo portal após o cadastro; os campos exatos dependem do acesso autorizado.'),validate,approve]},
 '99entrega':{webhook:true,docs:'https://entrega-api.99app.com/doc/',steps:[
 portal('Solicitar acesso à API de entregas; não reutilizar as credenciais da 99Food.'),
 credentials('Client ID e Client Secret OAuth 2.0, separados por ambiente.'),
 webhook('Cadastrar a URL no portal e configurar a chave de assinatura HMAC-SHA256 fornecida pela 99Entrega.'),validate,approve]},
 'uber-direct':{webhook:true,docs:'https://developer.uber.com/docs/deliveries/get-started',steps:[
 portal('Criar ou acessar a conta Uber Direct.'),credentials('Client ID, Client Secret e Customer ID.'),
 webhook('Cadastrar no painel Uber Direct e configurar a assinatura oficial.'),validate,approve]},
 'lalamove':{webhook:true,docs:'https://developers.lalamove.com/',steps:[
 portal('Cada lojista utiliza sua própria conta corporativa e carteira Lalamove. Uma conta Pitacco de teste é opcional.'),credentials('O lojista informa API Key e API Secret de produção da própria conta. O cofre global destina-se somente aos testes.'),
 webhook('Preparar receptor vinculado à conta de cada loja e registrar pela API autenticada, com autorização do titular.'),validate,step('Entrada em produção','Pitacco / lojista','A documentação recomenda testes em Sandbox, exige saldo para as chaves de produção e orienta comunicar a Lalamove quando a integração estiver pronta. Liberar somente após validação técnica e requisitos comerciais aplicáveis.')]},
 'pagbank':{webhook:true,docs:'https://developer.pagbank.com.br/',steps:[
 portal('Selecionar o produto PagBank e a modalidade de autorização da conta.'),callback,
 credentials('Token ou credenciais Connect, conforme o produto contratado.'),webhook('Configurar as URLs de notificação nas solicitações compatíveis.'),validate,approve]},
 'mercado-pago':{webhook:true,docs:'https://www.mercadopago.com.br/developers/pt',steps:[
 portal('Cadastrar a aplicação e escolher o produto.'),callback,credentials('Credenciais do aplicativo e autorização OAuth dos vendedores quando aplicável.'),
 webhook('Configurar notificações e assinatura no ambiente correspondente.'),validate,approve]},
 'asaas':{webhook:true,docs:'https://docs.asaas.com/reference/criar-novo-webhook',steps:[
 credentials('API Key do ambiente selecionado.'),webhook('Cadastrar URL, eventos e token de autenticação pela API quando disponível.'),validate,approve]},
 'ifood':{steps:[step('Conexão existente','Pitacco','Preservar Order e Events e os vínculos existentes. Utilize as ferramentas atuais de integração.'),step('Monitorar','Pitacco','Consultar a liberação e o histórico sem substituir o transporte de eventos existente.')]},
 'ifood-shipping':{steps:[step('Permissão Shipping','Fornecedor','Verificar autorização independente do Order/Events.'),step('Elegibilidade da loja','Pitacco','Confirmar disponibilidade e testar cotação com a ferramenta existente.'),approve]}
};
export function onboardingFor(provider){return Object.hasOwn(onboarding,provider)?onboarding[provider]:null;}
export function proposedWebhookUrl(provider,environment){
 if(!onboardingFor(provider)?.webhook||!['sandbox','production'].includes(environment))return null;
 return 'https://pitacco.com.br/api/integrations/webhooks/'+provider+'/'+environment;
}
export function validBootstrapReceipt(data,provider,environment){
 return !!proposedWebhookUrl(provider,environment)&&data?.protocol==='pitacco-webhook-bootstrap-v1'&&data.provider===provider&&data.environment===environment&&data.reachable===true&&typeof data.accepts_events==='boolean'&&data.provider_verified===false&&(!data.accepts_events||environment==='sandbox'&&['uber-direct','lalamove','mercado-pago'].includes(provider));
}
