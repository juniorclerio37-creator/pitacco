# Funcionários e permissões individuais

Status: primeira revisão de implementação, sem ativação em produção.
O cadastro atual de Lojista/Gestor continua intacto. Os novos perfis são propostas privadas, sem membership, sem convite enviado e sem acesso concedido. Não confundir propostas com contas ativas.

## Requisitos aprovados
- Gerente da loja cadastra funcionário diretamente e escolhe permissões de visualização e de ação.
- Perfis pré-definidos Cozinha, Atendimento, Expedição, Financeiro e Personalizado.
- Separar visualizar, criar, aceitar, preparar, cancelar e reimprimir pedidos.
- Não mostrar relatórios, faturamento, configurações ou outros módulos não autorizados.
- Mesmo controle no painel web, Windows e Android, limitado aos recursos disponíveis em cada app.
- Nenhum funcionário pode escalar privilégios ou acessar outra loja.
- Revogação de acesso deve ser efetiva no servidor, não apenas nos menus.

## Entregue nesta revisão
Catálogo de 26 capacidades, dependências, formulário e RPCs privadas de proposta, edição com controle de concorrência, cancelamento, auditoria e testes de isolamento. SQL em docs/sql/staff-access-proposals.sql é exclusivamente de staging até auditoria final.

## Antes de ativar
1. Inventariar RLS e todos os RPCs e Edge Functions, inclusive can_access_store e is_store_manager. Negar por padrão cada operação não mapeada para funcionários. Não reutilizar Lojista/Gestor como autorização ampla.
2. Separar dados de pedidos necessários à cozinha dos valores e contatos sensíveis: retornar projeções específicas via endpoints autorizados; não dar SELECT genérico em orders/products/finance.
3. Implementar criação/convite pelo servidor com e-mail confirmado, fluxo de senha pelo titular, sem expor service_role; vincular apenas depois de garantir enforcement em todas as superfícies. Evitar autorização baseada em raw_user_meta_data.
4. Implementar verificação das capacidades em cada RPC de aceitar/preparar/cancelar, criação, entregas, caixa, catálogo, financeiro, downloads, integrações, impressão e notificações. Manter controles de impressão exclusivos.
5. Adaptar menu e proteção de rotas, carregamento de dados e UI dos três clientes; sessão revogada não pode manter acesso.
6. Homologar com conta real de funcionário em staging e tentativas de acesso direto via API, outra loja, privilégios removidos, dados de finanças, mudança de papéis e regressões da loja atual. Só então migrar e publicar.

## Etapa 2 — backend restrito de cozinha (staging)
docs/sql/staff-kitchen-access.sql adds an explicit identity binding to a confirmed, isolated account, tied to the proposal revision. Only orders.view and orders.prepare are supported. No store_members membership is created, and editing/cancelling a proposal invalidates the old binding. Dedicated projection returns order reference, stage and item names/quantities, not the raw receipt, payment or contact columns. A narrow own-order ready transition preserves accepted/preparing, schedule, and delivery state guards and writes the original audit event. No partner transition yet; do not expose activation until modifiers/notes, all client routing and legacy endpoint audit are complete. Tests cover direct row denial, isolation, read-only scope, unconfirmed email, unsupported permission, idempotency and revocation. Account invitation/creation and the remaining 24 capabilities are not implemented.

## Etapa 3 — tela restrita e complementos (staging)
Projeção da cozinha inclui complementos/adicionais/modificadores, grupos/frações de pizza e observações por item. Sem campos estruturados de preço, custo, pagamento ou contato. Observações digitadas pelo cliente podem conter informação pessoal. StaffKitchenWorkspace.jsx usa RPCs restritos, limpa dados em falha de autorização e consulta enquanto visível. Ainda não montado no login dos três clientes: depende da auditoria de endpoints antigos e roteamento de identidade. Testes de projeção e cliente adicionados. Não ativar em produção.

### Correção de validação da etapa 3
A revisão fec8f02 falhou por duplicação acidental de trechos SQL na geração de funções de projeção. Reconstruído o SQL a partir da revisão anterior, com teste de unicidade das definições. Aguardando nova validação PostgreSQL.

## Etapa 4 — roteamento autenticado (staging)
A identidade restrita fica registrada mesmo após revogação. RPC pitacco_staff_session_route verifica sessão ativa e retorna legacy ou staff; revogado permanece staff com lista vazia. O shell compartilhado pode montar a área exclusiva de cozinha com VITE_PITACCO_STAFF_STAGING=1; por padrão o build de produção não altera o login. A tela de login de staging usa o SDK atual e opção de sessão Windows, não concede vínculo legado. Testes novos cobrem respostas inválidas, revogação e isolamento. Não é integração homologada: ainda necessário revisar a limpeza de estado nativo em trocas de sessão, fluxos de cadastro/convite e todas as rotas/RPCs antigos antes de ativar a configuração na produção.

## Etapa 5 — convites individuais (staging)
SQL em docs/sql/staff-invitations.sql: gestor com vínculo explícito emite um código aleatório de uso único, validade 48h, persistido somente como hash. Novo código invalida o anterior; alterações de revisão invalidam convites antigos. Resgate requer e-mail confirmado correspondente ao perfil, sessão ativa, conta isolada, gestor emissor ainda autorizado e capacidades já implementadas. Não cria store_members nem dá acesso legado. Testes de replay, e-mail incorreto/não confirmado, cancelamento e revisão adicionados. Corrigido acesso a snapshot nulo no shell inicial. Este commit não envia e-mails nem monta o formulário de convite; criação de conta por Auth e UX de entrega/resgate ainda pendentes. Não ativar em produção.

## Etapa 6 — interface de convites (staging)
Correção de compatibilidade do hash: SHA-256 nativo do PostgreSQL sobre UTF-8, sem depender de extensions.digest no emulador. Gestor pode consultar estado de convite/vínculo, gerar código, copiar manualmente para o destinatário, cancelar ou revogar vínculo e convite em uma transação. A página exclusiva /app/?pitacco_staff_join=1 permite cadastrar conta com senha própria e confirmação de e-mail pelo Auth ou entrar numa conta já criada; o código é enviado apenas ao RPC de resgate, nunca em URL ou armazenamento. Nenhum e-mail real foi enviado. O build mantém o fluxo atrás de VITE_PITACCO_STAFF_STAGING=1; é necessário confirmar SMTP, confirmação obrigatória de e-mail (sem autoconfirmação), URLs permitidas de redirecionamento, testes de navegador e auditoria do acesso legado antes de publicar. Somente cozinha está implementada para convite, outras capacidades permanecem propostas.

## Etapa 7 — separação de identidades e regressões de API (staging)
Adicionados gatilhos privados de proteção em ambos os sentidos: contas restritas (inclusive revogadas) não podem receber store_members, e contas com vínculo legado não podem adquirir o marcador restrito. O bloqueio consultivo transacional por identidade coordena os dois tipos de escrita. Testes adicionais exercitam diretamente cancelamento, decisão de pedido, relatórios financeiros, cadastro da loja e controle do dispositivo de impressão com a conta de cozinha, bem como tentativas privilegiadas de inserir ou transferir membership. Aguardando execução CI; não constitui auditoria completa. Ainda pendentes testes concorrentes específicos, auditoria de criação de conta/rotas antigas e Edge Functions, homologação de SMTP e as outras 24 capacidades. Não ativar em produção.

## Etapa 8 — histórico restrito de pedidos (staging)
Adicionada capacidade orders.history, dependente de orders.view, com RPC de leitura dedicado, limite de 100 registros finalizados/cancelados/recusados em 30 dias, sem valores, contatos ou observações. Convites e roteamento passam a reconhecer essa terceira capacidade; a área compartilhada oferece uma aba Histórico somente quando concedida. Testes de isolamento entre lojas, negação sem permissão, limite temporal, projeção e cliente adicionados. O catálogo completo continua em proposta; aceite/recusa manual, criação de pedidos e reimpressão ainda precisam de integração com as regras existentes, inclusive agendamento, pagamentos e exclusividade de impressão. Sem mudança no fluxo de aceite, impressão ou produção. Validação CI pendente.

## Etapa 9 — cancelamento restrito (staging)
Quarta capacidade: orders.cancel, dependente de orders.view. RPC específico com autorização, lock de revisão/vínculo, escopo de loja, motivo e auditoria. Reutiliza a rotina de cancelamento existente por cópia privada com guardas estritas, sem alterar a rotina administrativa. Não cancela pedidos de marketplace ou já coletados; pagamento registrado exige revisão do gestor e não é estornado automaticamente. A interface permite confirmação de cancelamento apenas quando o servidor concede a ação. Testes de isolamento, repetição, negativa e convite adicionados. Aguardando CI; as demais 22 capacidades não estão implementadas no servidor. Não ativar produção.

## Etapa 10 — consulta de entregas (staging)
Quinta capacidade, delivery.view, com área exclusiva e sem dependência de orders.view. Projeção dedicada de até 100 entregas em andamento, número do pedido, origem, status, modalidade e indicação de alocação. Não retorna endereço, dados pessoais ou financeiros, nem permite alocar, realocar, concluir ou alterar entregas. Convite, vínculo e roteamento aceitam perfil exclusivamente de expedição; as permissões de ações de pedidos continuam exigindo orders.view. Testes de conta exclusiva, negação de API de cozinha, isolamento entre lojas, projeção e convite adicionados. CI pendente. Restam 21 capacidades; integração de aceite/recusa, criação e impressão ainda pendente. Não ativar produção.

## Etapa 11 — consultas de cardápio, estoque, clientes e vendas (staging)
Quatro capacidades independentes: catalog.view, inventory.view, customers.view, reports.view. RPC único com lista fechada de módulos, autorização individual por loja, paginação de 50 registros, projeções explícitas e área compartilhada com navegação restrita. Cardápio: nome, preço, situação no menu; estoque: insumos, saldo e mínimo sem custos; clientes: nome e telefone apenas do cadastro próprio, sem dados de marketplace, endereço ou gastos; relatórios: venda bruta e número de pedidos aceitos/históricos por dia nos últimos 30 dias, sem lucro, caixa ou despesas. Convites e roteamento aceitam cada módulo isoladamente. Testes de negativa, escopo, projeção, paginação e cliente adicionados. Limitações: não é o editor completo do cardápio, estoque de produto acabado ou CRM completo; relatórios são resumo de vendas. Restam 17 capacidades. CI pendente, não ativar produção.

## Etapa 12 — movimentação de estoque (staging)
Corrigida a expressão regular da consulta de clientes que tinha introduzido um commit indevido dentro da função. Adicionado inventory.manage limitado a entradas e saídas manuais de insumos, com autorização e bloqueio transacional, motivo, autor, proteção de repetição por UUID e ledger existente. A interface permite registrar movimentos. Ainda não inclui edição de fichas técnicas, custos, cadastro de insumos ou estoque de produtos acabados. Testes de negativa, escopo e idempotência adicionados. CI pendente. Não ativar produção.

## Etapa 13 — consultas financeiras e de caixa (staging)
Corrigido erro de sintaxe do relatório de vendas (alias reservado day, agora sale_date). Duas novas capacidades independentes: cash.view (recebimentos registrados por dia, não saldo físico do caixa) e finance.view (resumo de vendas, taxas, recebimentos, despesas e acertos de entregadores nos últimos 30 dias, sem dados de clientes, credenciais ou descrições privadas). Sem lançamento, edição, baixa, lucro detalhado, ajuste de saldo ou acesso ao gateway. Testes de isolamento e permissão adicionados. A revisão anterior falhou no SQL antes de executar os testes de novas funções; esta revisão aguarda CI. Não ativar produção.

## Etapa 14 — aceite e recusa próprios imediatos (staging)
Capacidade orders.accept, dependente de orders.view. Reutilização da definição canônica de aceite com autorização privada restrita; impressão, estoque e demais efeitos da rotina original são preservados, sem novos dispositivos ou fluxos automáticos. Recusa somente pendente e sem pagamento/entrega registrados, com motivo e auditoria. Agendados, fiado e marketplace ficam fora desta primeira implementação; ainda exigem integração específica. Testes de permissão, escopo, repetição e auditoria adicionados; CI pendente. Não ativar produção.

## Etapa 15 — segunda via (staging)
Corrigido o teste de aceite: cria uma conta de fiado válida e uma reserva manual, preservando os gatilhos existentes. Nova capacidade orders.reprint, com motivo obrigatório e identificador de solicitação estável em tentativas repetidas. Usa a rotina canônica e a fila de impressão existente; não cria ou vincula dispositivo e não expõe recibo bruto ao funcionário. Restrita a pedidos próprios aceitos; concluídos exigem também histórico. Sem impressão de marketplace nesta revisão, nem confirmação física de impressão. Testes de permissão, fila e repetição adicionados. CI pendente. Não ativar produção.

## Etapa 16 — operações de expedição (staging)
Adicionadas delivery.assign (alocar/realocar) e delivery.manage (retirar entregador e retomar alocação automática). Dependem de delivery.view. Utilizam as rotinas de rota existentes em entradas privadas autorizadas, confirmam desvios, respeitam capacidade, pedido pronto, situação anterior, coleta, provedor e vínculo com loja. Apenas frota própria da mesma loja e pedidos próprios; não inclui ocorrências completas, marketplace ou alteração de estado pelo entregador. Testes de separação de funções e fluxo adicionados. CI pendente. Não ativar produção.

## Etapa 17 — disponibilidade e despesas (staging)
Adicionadas implementações parciais de catalog.manage e finance.manage com dependência da consulta correspondente. Controle de publicação do produto com verificação do estado anterior e auditoria, sem editar preço, custo, grupos ou fotos. Registro de despesas com valor, descrição, autor e UUID de tentativa, usando a tabela existente. Não permite edição/exclusão de despesas, estorno ou baixa financeira. Testes adicionados; CI pendente. Não ativar produção.

## Etapa 18 — dinheiro na retirada e nome de entregador (staging)
Implementações parciais de cash.manage (com cash.view) e couriers.manage (área independente). Recebimento manual de dinheiro apenas para pedidos próprios aceitos de retirada, sem pagamento confirmado, sem entrega ou venda de balcão já paga; reutiliza a rotina canônica, preserva auditoria e repetição por UUID. Não confirma Pix, cartões, pagamentos do entregador, fiado ou gateway. Frota própria: consulta nome, atividade e disponibilidade; edição somente do nome com verificação de estado anterior e auditoria. Não cria entregador nem altera conta, vínculo, turno ou tarifa. Testes adicionados; CI pendente. Não ativar produção.

## Etapa 19 — criação simples e pausa do cardápio (staging)
Implementações parciais de orders.create e store.settings. Retirada imediata com dinheiro, um produto sem grupos ativos de complementos, preço e validação pela rotina canônica de checkout; não retorna token de acompanhamento. UUID de tentativa e fingerprint ligados ao autor, sem duplicação. Não inclui entrega cotada, balcão, múltiplos produtos, complementos, outros pagamentos ou fiado. Configuração de loja: pausa/retomada do cardápio digital com revisão, auditoria e locks compatíveis com checkout; preserva horários e habilitação de agendamentos. Não inclui edição de horário, integrações ou dados cadastrais. Testes adicionados; CI pendente. Não ativar produção.

## Etapa 20 — observações de clientes e suspensão de cupons (staging)
Implementações parciais de customers.manage e loyalty.manage. Observações operacionais próprias por telefone de cliente já existente no CRM de canais próprios, com revisão e tabela privada, sem alterar perfis de dispositivo, telefone, endereço, fiado ou marketplace. Gestor pode consultar a anotação via RPC; integração com tela normal do gestor ainda pendente. Fideliza+: lista e suspensão de cupons públicos comuns, sem reativação, alteração de desconto, campanhas, recompensas ou ledger. Testes de escopo e negativa adicionados. CI pendente; não ativar produção.
