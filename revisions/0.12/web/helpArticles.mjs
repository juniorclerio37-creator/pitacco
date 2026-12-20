// Curated instructions: use exact merchant route IDs; never mutate settings from a guide.
export const helpCategories=[
 {id:'start',title:'Primeiros passos',icon:'Rocket'},
 {id:'menu',title:'Cardápio digital',icon:'Store'},
 {id:'orders',title:'Pedidos e impressão',icon:'Printer'},
 {id:'delivery',title:'Entregas e motoboys',icon:'Bike'},
 {id:'integrations',title:'Integrações',icon:'Plug'},
 {id:'finance',title:'Financeiro e pagamentos',icon:'Wallet'}
];
const step=(title,body,route,label)=>({title,body,route,label});
const article=(id,category,title,summary,steps,check,fix)=>({id,category,title,summary,steps,check,fix});
export const helpArticles=[
 article('publish','menu','Como publicar o cardápio','Prepare os produtos, pagamentos e atendimento antes de compartilhar o link.',[
 step('Cadastre os produtos','Abra Cardápio > Produtos. Crie um produto, informe nome, categoria, preço e foto, confira se está disponível para venda e salve. Repita para os demais itens.','Produtos','Ir para produtos'),
 step('Configure os pagamentos','Abra Configurações > Formas de pagamento. Selecione as formas que sua loja realmente aceita. Para Pix automático, confira antes se a integração de pagamento está ativa. Salve as alterações.','Pagamentos da loja','Configurar pagamentos'),
 step('Defina entrega e retirada','Em Dados da loja, confira o endereço e o ponto no mapa. Em Área de entrega, cadastre o raio e as taxas. Em Horários de funcionamento, confira os dias e horários. Em Formas de pagamento, revise as modalidades de atendimento.','Área de entrega','Configurar entrega'),
 step('Publique e confira','Em Formas de pagamento, ative a publicação do cardápio e salve. Volte à Visão Geral e abra o link público. Confira os itens e simule a montagem do carrinho sem finalizar um pedido real.','Pagamentos da loja','Abrir configurações')
 ],'O link público deve abrir e exibir os produtos disponíveis, preços e modalidades configuradas.','Se o cardápio não abrir, confira a publicação, se há produtos ativos, horários e modalidades. Se o endereço não tiver taxa, revise a área de entrega.'),
 article('setup','start','Configure sua loja pela primeira vez','Confira os dados básicos para iniciar a operação.',[
 step('Revise a identificação','Em Configurações > Dados da loja, preencha nome, endereço completo e contato comercial. Salve e confirme o ponto correto no mapa.','Minha Loja','Abrir dados da loja'),
 step('Defina os horários','Abra Horários de funcionamento. Configure os dias de funcionamento, períodos e exceções que a loja utiliza. Salve e confira o resultado.','Horário de funcionamento','Configurar horários'),
 step('Confira a preparação','Abra Primeiros passos para verificar os dados que ainda faltam. Resolva cada item indicado antes de divulgar o cardápio.','Primeiros passos','Ver preparação')
 ],'A verificação da loja indica cadastro básico pronto para testes.','Caso ainda falte algum item, abra a configuração indicada, salve e volte à verificação.'),
 article('products','menu','Cadastrar produtos e complementos','Crie produtos com opções adicionais e preços corretos.',[
 step('Crie a categoria','Em Cardápio > Categorias, cadastre a categoria usada no cardápio e salve.','Categorias','Abrir categorias'),
 step('Cadastre o produto','Em Produtos, abra o cadastro, selecione a categoria, informe nome, preço, descrição e foto. Salve o item.','Produtos','Abrir produtos'),
 step('Configure complementos','Em Complementos, cadastre ou reutilize um grupo, informe as opções e preços, ajuste os limites de seleção e vincule o grupo ao produto.','Complementos','Abrir complementos')
 ],'No cardápio público, o produto aparece na categoria certa e a montagem respeita os limites e preços.','Se um complemento não aparecer, confira se o grupo está vinculado ao produto e se a opção está disponível.'),
 article('pizza','menu','Como cadastrar uma pizza','Defina tamanhos, sabores, bordas e a regra de cobrança.',[
 step('Crie o item pizza','Em Cardápio > Produtos, abra o cadastro e escolha Pizza (montagem personalizada). Informe nome, categoria e a foto do item, independentemente do número de sabores.','Produtos','Abrir produtos'),
 step('Defina os tamanhos','Na etapa Tamanhos, cadastre cada tamanho vendido e o número máximo de sabores permitido. Confira se as opções correspondem ao que a cozinha consegue produzir.'),
 step('Cadastre os sabores','Na etapa Sabores, cadastre ou importe os sabores da biblioteca e revise seus nomes e ingredientes.'),
 step('Bordas e preços','Em Bordas e adicionais, configure as opções que o cliente pode selecionar. Em Preços, preencha os valores por tamanho e sabor e escolha a regra de cobrança disponível. Confira a prévia antes de salvar e publicar.')
 ],'Simule uma pizza de um sabor e outra de dois sabores no cardápio público e confira o preço, a foto do item e as opções.','Se a publicação estiver bloqueada, confira os campos obrigatórios, tamanhos, sabores e preços.'),
 article('orders','orders','Receber, aceitar e finalizar pedidos','Aprenda o fluxo operacional dos pedidos próprios e marketplaces.',[
 step('Abra Pedidos','Identifique a origem do pedido e confira itens, pagamento, modalidade e observações antes de aceitar.','Pedidos','Abrir pedidos'),
 step('Prepare e sinalize','Após o aceite, acompanhe o pedido pela etapa Em preparo. Marque Pronto quando a produção terminar.'),
 step('Despache corretamente','Em entrega própria, atribua um entregador e acompanhe a saída. Para entrega parceira, siga a situação informada pelo marketplace; não encaminhe ao entregador próprio. Se for retirada, conclua quando o cliente retirar.'),
 step('Conclua e confira','Acompanhe a confirmação de entrega e o código quando exigido. Confira o histórico e evite duplicar a conclusão.')
 ],'O pedido passa pelas etapas corretas e aparece no histórico após a conclusão.','Se uma etapa não avançar, confira o status no marketplace, o diagnóstico e a origem antes de tentar novamente.'),
 article('printing','orders','Como ativar a impressão automática','Configure o Pitacco Windows e valide a impressora física.',[
 step('Instale o aplicativo','Abra Configurações > Aplicativos e downloads. Baixe o instalador oficial do Windows no computador da loja e execute a instalação.','Aplicativos e Downloads','Abrir downloads'),
 step('Vincule a loja','Abra o Pitacco Windows, entre com a conta autorizada, selecione a loja correta e vincule o computador conforme a orientação exibida.'),
 step('Configure a impressora','No aplicativo Windows, abra Configurações de impressão. Escolha a impressora instalada no Windows, largura do papel e setores de impressão. Salve e confira o modelo de nota.'),
 step('Teste e ative','Use o teste de impressão do aplicativo Windows. Confirme que a impressão física saiu corretamente, então ative a impressão automática no aplicativo e acompanhe o próximo pedido sem reimprimir à toa.')
 ],'O teste físico é impresso na impressora selecionada. A impressão pelo navegador continua manual.','Se não imprimir, confirme impressora ligada e selecionada, fila e spooler do Windows, conexão do aplicativo e configuração do setor. Não reenvie todos os pedidos.'),
 article('manual-print','orders','Imprimir um pedido pelo navegador','Use a janela de impressão do computador quando precisar de uma via.',[
 step('Localize o pedido','Abra Pedidos e selecione o pedido aceito que deseja imprimir.','Pedidos','Abrir pedidos'),
 step('Abra a impressão','Use a ação Imprimir no navegador. Confira o conteúdo da nota na janela de impressão do sistema.'),
 step('Selecione a impressora','Escolha a impressora instalada e a configuração do papel. Confirme apenas uma vez e retire a nota.')
 ],'A nota sai na impressora selecionada.','A função do navegador é manual; para impressão automática, instale e configure o Pitacco Windows.'),
 article('delivery-area','delivery','Configurar área de entrega e taxas','Defina para quais endereços sua loja atende.',[
 step('Confirme o ponto da loja','Abra Dados da loja, confira endereço e local no mapa e salve o ponto real do estabelecimento.','Minha Loja','Abrir dados da loja'),
 step('Defina área e taxa','Abra Área de entrega e informe o raio ou a área de atendimento disponível na configuração. Cadastre as taxas e prazos das faixas utilizadas. Salve.','Área de entrega','Abrir área de entrega'),
 step('Simule um endereço','Abra o cardápio público e simule endereços de dentro e fora da área. Confira a taxa e prazo antes da conclusão do pedido.')
 ],'A entrega é oferecida na área cadastrada, com taxas e prazos compatíveis.','Se a taxa não aparecer, confira o ponto da loja, a área cadastrada e se a entrega está habilitada.'),
 article('couriers','delivery','Cadastrar e operar com motoboys','Vincule o entregador e acompanhe uma entrega própria.',[
 step('Cadastre o entregador','Abra Entregas > Cadastro de motoboys. Cadastre o entregador e siga as instruções de acesso ao aplicativo.','Entregadores','Abrir cadastro'),
 step('Configure a distribuição','Em Gestão de entregas, revise a distribuição manual ou automática e as regras de pedidos por rota. Salve a configuração aplicável à loja.','Entregas','Abrir entregas'),
 step('Acompanhe a coleta','Com o pedido pronto, atribua ou confira a atribuição do motoboy. No aplicativo, ele confirma a chegada à loja, coleta e saída para entrega.'),
 step('Conclua a entrega','O motoboy confirma chegada ao cliente, cobrança quando pertinente e conclusão com código quando exigido. Acompanhe pelo painel.')
 ],'A entrega aparece vinculada ao motoboy e avança até concluída.','Se não for possível alocar, confira se o pedido é de entrega própria, a disponibilidade do motoboy e as regras da loja.'),
 article('marketplaces','integrations','Como conectar iFood e 99Food','Gerencie as contas autorizadas de cada marketplace.',[
 step('Abra a central','Acesse Integrações > Central de integrações. Localize iFood ou 99Food e abra Gerenciar.','Integrações','Abrir integrações'),
 step('Vincule a conta','Siga as instruções de autorização da plataforma escolhida e identifique o restaurante correto. Não compartilhe senhas ou tokens com o suporte.'),
 step('Confira a autorização','Verifique se a conta aparece autorizada e ativa. Se houver várias marcas, confirme a identidade de cada conta e aguarde as verificações necessárias.'),
 step('Valide o recebimento','Ao chegar um pedido legítimo do marketplace, confira a marca de origem no painel, os itens, pagamento e logística. Não crie pedidos fictícios na operação.')
 ],'A conta autorizada aparece ativa e os pedidos chegam identificados pelo marketplace.','Se aparecer autorização pendente, revise a situação do vínculo no provedor e abra um chamado com a marca e a mensagem exibida.'),
 article('multishop','integrations','Gerenciar múltiplas contas de marketplaces','Organize marcas diferentes dentro da mesma loja.',[
 step('Abra a integração','Acesse a Central de integrações, selecione o marketplace e abra a área de contas vinculadas.','Integrações','Abrir integrações'),
 step('Adicione uma conta','Siga o fluxo de cadastro e autorização para a conta adicional. O Pitacco permite até três contas por marketplace quando o recurso estiver habilitado.'),
 step('Identifique as marcas','Confira o nome de cada restaurante e sua situação. No painel de pedidos, use o filtro de conta para verificar a origem.','Pedidos','Abrir pedidos')
 ],'Cada marca aparece vinculada à sua própria conta; pedidos e financeiro respeitam a identificação.','Se faltar uma conta, não reutilize credenciais de outra marca. Consulte o estado do vínculo e envie o nome da conta ao suporte.'),
 article('pix','finance','Configurar Pix e outros pagamentos','Revise as formas de pagamento de seu cardápio.',[
 step('Configure o provedor','Em Integrações, abra o provedor de pagamentos disponível e siga o fluxo de autorização, quando usar pagamento automático.','Integrações','Abrir integrações'),
 step('Ative os meios aceitos','Abra Configurações > Formas de pagamento. Habilite os meios que deseja receber e revise as condições de pagamento conforme a modalidade. Salve.','Pagamentos da loja','Abrir pagamentos'),
 step('Confira no checkout','No cardápio público, monte um carrinho de teste sem efetuar uma cobrança indevida e confira as opções apresentadas.')
 ],'O checkout mostra apenas os meios habilitados, com a configuração de pagamento correta.','Para Pix automático, confira o vínculo e o status do provedor. Não registre Pix como pago sem confirmação real.'),
 article('profit','finance','Consultar o resultado por pedido','Entenda os custos e o resultado do pedido.',[
 step('Revise os custos','Cadastre os custos e insumos usados pelos produtos para que o relatório tenha uma base adequada.','Estoque','Abrir insumos'),
 step('Abra o relatório','Em Financeiro > Resultado por pedido, selecione o período e os filtros disponíveis.','Resultado por pedido','Abrir resultado por pedido'),
 step('Confira as informações','Revise vendas, descontos, taxas e custos registrados. Compare com os comprovantes e extratos do provedor se houver divergência.')
 ],'O resultado é apresentado com os dados disponíveis para o período; custos não cadastrados podem distorcer a estimativa.','Se um valor divergir, compare a origem, descontos e taxas e informe o número do pedido ao suporte.'),
 article('loyalty','finance','Configurar Fideliza+','Defina regras do programa de fidelidade.',[
 step('Abra as configurações','Em Fideliza+, abra Programa de pontos ou Benefícios, conforme o recurso utilizado.','Programa de pontos','Abrir programa de pontos'),
 step('Revise as regras','Configure as regras de pontuação, resgate, cashback ou cupons disponíveis para sua loja. Salve somente as condições que pretende oferecer.'),
 step('Confira o cliente','No cardápio, confira a apresentação dos benefícios e o vínculo do cliente. Pedidos fiado não devem gerar pontuação nem aplicar cupom.')
 ],'Os benefícios aparecem para clientes elegíveis conforme a configuração.','Se não houver pontos, confira a elegibilidade, a situação do pedido e o cadastro do cliente.'),
 article('credit','finance','Gerenciar fiado e contas a receber','Acompanhe as vendas fiado e os recebimentos.',[
 step('Verifique a habilitação','Abra Clientes > Fiado / Caderneta. Confira se o recurso está habilitado e cadastre ou selecione um cliente autorizado.','Fiado / Caderneta','Abrir fiado'),
 step('Confira os pedidos','Revise as vendas fiado do cliente, a situação e os valores antes de registrar um pagamento.'),
 step('Registre recebimentos','Na área de contas a receber, confira o valor efetivamente recebido e registre apenas o pagamento real.','Contas a receber','Abrir contas a receber')
 ],'O saldo do cliente reflete os recebimentos registrados.','Se o cliente estiver bloqueado ou fora das regras, não force a venda; revise o cadastro e a confirmação exigida.')
 ];
export const recommendedIds=['publish','printing','marketplaces'];
const normal=value=>String(value??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim();
export function searchHelp(query,category=''){
 const tokens=normal(query).split(/\s+/).filter(Boolean);
 return helpArticles.filter(a=>(!category||a.category===category)&&tokens.every(word=>normal([a.title,a.summary,a.check,a.fix,...a.steps.flatMap(s=>[s.title,s.body]),helpCategories.find(c=>c.id===a.category)?.title].join(' ')).includes(word)));
}
