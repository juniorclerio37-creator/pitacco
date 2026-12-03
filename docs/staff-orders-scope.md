# Pitacco Pedidos — acesso operacional de funcionários (escopo aprovado em 03/12/2026)

Substitui o objetivo anterior de oferecer 26 permissões em todo o sistema. A implementação anterior permanece como referência de segurança em staging; não publicar suas áreas administrativas como acesso de funcionário. Nenhuma alteração no painel completo do lojista, no Control Center ou nas regras comerciais.

## Identidade e acesso
- Funcionário entra com conta individual no Pitacco Pedidos para Android (celular/tablet). Lojista continua com acesso normal ao mesmo aplicativo e aos painéis. Cadastro, permissões, revogação e auditoria administrados pelo gestor da loja.
- Separar o fluxo de criação da leitura de pedidos: orders.create NÃO depende de orders.view. Quem só cria abre diretamente Novo Pedido, não recebe listas de pedidos, histórico, detalhes de vendas anteriores, relatórios, eventos contendo dados de outros pedidos nem permissões financeiras. Após criar, confirmação mínima de sucesso e novo formulário.
- Reutilizar convites de uso único, vinculação à loja, identidade restrita, sessão válida, revogação imediata e isolamento RLS. Autorizar toda operação no servidor, não apenas pelo menu. Aplicativos web/Windows administrativos e Control Center não montam workspace de funcionário. Não usar user-agent, flag do cliente ou identificação de dispositivo como única barreira de segurança.
- Presets de interface: somente novo pedido, cozinha, operação completa. O gestor escolhe permissões individuais; ações sobre pedidos existentes exigem a leitura pertinente, sem conceder criação implicitamente.

## Capacidades operacionais
- Novo pedido: catálogo de venda e complementos estritamente necessários, cadastro mínimo de cliente, retirada, balcão, entrega e mesa/comanda quando habilitada. Preços, estoque, opcionais, frete, descontos e regras comerciais validados pelo checkout canônico. Não expor custo, credenciais, listagem geral do CRM ou dados financeiros administrativos.
- Pedidos: visualização em andamento e ações separadas de aceitar/recusar, preparo/pronto, cancelar, alocar/realocar entregador, reimprimir; histórico separado. Recebimentos pendentes e mesas/comandas têm permissões próprias.
- A escolha Pago no ato ou Pagar depois faz parte de Novo Pedido. Pago no ato exige recebimento real confirmado pelo atendente e método habilitado, no valor final calculado pelo servidor. Não declarar Pix automático pago sem confirmação do provedor. A cobrar não cria recebimento; para entrega, pagamento na entrega; para retirada, pagamento na retirada; consumo local, pagamento ao final. Fechar valores pendentes depois exige permissão de recebimentos. Não confundir pagamento pendente com fiado.
- Mesas/comandas opcionais por estabelecimento, desligadas por padrão para lojas que não usam atendimento local. Abrir comanda, adicionar itens e fechar comanda são operações distintas. Consulta estritamente limitada ao escopo concedido; um funcionário só de Novo Pedido pode registrar uma venda sem receber acesso à lista de comandas; adicionar itens a uma comanda existente exige a capacidade de mesas/comandas. Identificação de mesa não substitui autenticação. Evitar duplicar pedido, recebimento, estoque e comissão na abertura/adição/fechamento. Definir transições e testes antes de implementação.
- Impressão de cozinha segue configuração da loja e não inclui dados financeiros ou de entrega. Reimpressão autorizada continua independente. Preservar dispositivo principal, exclusividade de impressão e aceite automático, sem alterar regras ou ativar automação por identidade restrita.

## Plano de implementação / gates
1. Reduzir catálogo efetivo de permissões e retirar concessão de capacidades administrativas. Remover acesso a endpoints antigos indevidos também no banco, mesmo que cliente legado os invoque. Não migrar/ativar automaticamente perfis antigos de staging.
2. Implementar criação independente da leitura, com autorização específica e confirmação mínima. Testes negativos de leitura, inscrição em eventos e ações diretas por conta exclusivamente de criação; garantir que esta conta consegue criar.
3. Reusar experiência de Novo Pedido existente e checkout canônico com complementos, cotações, pagamento e idempotência. Não reutilizar atalhos administrativos sem auditoria.
4. Implementar recebimentos no ato e depois com registro de autoria, valores exatos, idempotência e conciliação. Garantir que conta só de criação não liquida pedidos existentes; não alterar comissão Flex, Fixo ou pagamentos de marketplace.
5. Implementar módulo opcional de mesas/comandas, incluindo testes de concorrência, fechamento, reabertura se suportada, cancelamentos, impressão, estoque e cobrança única. Preservar modos já existentes.
6. Validar em banco isolado, testes negativos de RPC/RLS/Edge, Android real com contas restritas e gestor, atualização de sessão/revogação e dispositivos de impressão. Ensaio VPS e publicação somente após validação completa.

## Estado na aprovação
Etapas 25 e 26 tiveram os quatro pipelines aprovados na revisão c28d7d87ad45d006f393f7e65e9a0ced23154f0e. O carrinho de staging ainda exige orders.view e só oferece retirada em dinheiro sem complementos; não atende ao novo escopo. Nenhuma implementação nova é alegada por este documento; a flag de produção permanece desativada.
