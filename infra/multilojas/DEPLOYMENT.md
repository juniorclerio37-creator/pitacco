# Multilojas #409 — implantação controlada (rascunho, NÃO executar em produção)

## Estado
- PR #410, revisão em rascunho. Base SQL e overlay tardio são ensaios, não migrations implantadas.
- Conta piloto atual permanece no serviço existente. As contas adicionais usam fila SQLite criptografada, credenciais e bloqueios separados.
- Trabalhadores novos: intake, actions, logistics, renewal. O receptor e o courier mantêm o endpoint existente e exigem opt-in separado.
- Identidade de pedido e marca permanecem imutáveis. A unicidade legada (store_id, provider_order_id) continua: uma colisão entre contas é rejeitada; não há promessa de suportar IDs externos duplicados até auditoria de todos os consumidores.
- A conta piloto NÃO deve ser inscrita no manifesto novo enquanto sua fila e diários estiverem ativos; requer transição explícita que preserve pedidos antigos e não dependa de adivinhação de identidade. Os pedidos antigos continuam no fluxo legado.

## Portões obrigatórios antes de instalação
1. Conferir seis workflows da revisão EXATA, incluindo os logs PASS #409 scoped full-schema courier PIN completion and payment protection.
2. Inventariar o banco efetivo da VPS (funções, ACLs, RLS, triggers, índices de expressão, hotfixes posteriores à base de CI), serviços, timers, caminhos, credenciais, filas e gates. NÃO executar SQL de ensaio em produção. Reconciliar as diferenças e gerar migration de produção revisada, com ensaio em clone e rollback.
3. Homologar autorização real iFood/99Food para cada merchant/shop. Não pedir ou publicar segredos no GitHub. Verificar limites e contrato oficial, incluindo unicidade dos IDs de pedido.
4. Preparar artefatos por SHA fixo, backup criptografado e rollback compatível com ordens em trânsito. Nunca remover os registros históricos, reimportar ou reimprimir.
5. Validar as funções Edge de marca, leitura de logo pela comanda e acesso do operador Windows; testes reais 58/80 mm, reimpressão, ausência de imagem, impressão de cozinha e roteamento opcional por conta.
6. Testes das seis contas simultâneas, isolamento entre lojistas, agrupamento com capacidade global, devolução após coleta, código obrigatório, pagamento online/dinheiro, cancelamento, Flex e financeiro. Não realizar pedidos, cobranças ou estornos reais para teste sem autorização específica.

## Preparação dos serviços (somente depois dos portões)
- Preservar binários/unidades/filas originais; instalar versão nova em diretório separado /opt/pitacco-99food-production/multishop (root:root, 0700).
- Cofre raiz /etc/pitacco/99food-production/accounts/<connection UUID>/ (root:root 0700). Arquivos 0600: app-secret.cred, auth-token.cred, inbox-key.cred. Cada credencial criptografada tem nome com sufixo UUID; chave AES exclusiva por conexão. Nenhuma cópia automática do token piloto.
- Manifesto privado multishop-runtime.json (0600), versão 1, enabled=false inicialmente; accounts contém somente registros do inventário SQL privado, sem credenciais. Campos store_id, connection_id, app_id, app_shop_id, shop_id, slot, environment, authorized, cutover, actions, logistics. Gerar a partir de autorização comprovada, nunca de webhook. Comparação exata em cada execução.
- multishop_preflight.py faz consulta oficial somente leitura do shop e verifica cofre/registro sem imprimir credenciais. Não renova tokens, não envia POST nem habilita serviços.
- Unidades .service/.timer propostas nesta pasta: verificar com systemd-analyze verify. Não instalar timers ativos por padrão. Para renewal usar intervalo mais longo em drop-in revisado. Ajustar timeout/concorrência de acordo com quantidade de lojas; nunca deixar uma conta monopolizar o serviço.
- Receptor: manter as restrições loopback, InaccessiblePaths para Docker/cofre, LoadCredentialEncrypted de cada segredo/chave e LoadCredential do snapshot privado não secreto. Snapshot do registro autorizado deve ser regenerado e receptor recarregado em revogação; até isso acontecer não confundir ACK durável com processamento. Não habilitar recepção de contas novas sem fila e worker já validados.
- Courier: autenticar sessão e resolver vínculo pelo pedido/entrega atribuída. Opt-in separado, sem fallback para conta piloto em pedido identificado.
- Variáveis PITACCO_99FOOD_MULTISHOP_WORKERS_ENABLED, PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED e PITACCO_99FOOD_MULTISHOP_COURIER_ENABLED começam false. Flags SQL individuais também false. Não alterar os gates ativos do piloto.

## Rollback
Bloquear novos envios e novos vínculos, mantendo evidência durável de operações reservadas/acknowledged e filas pendentes. Não reenviar mutações incertas. Reconciliar operações já enviadas antes de remover qualquer serviço/overlay. Manter dados de marca e pedidos. Não retornar a código que interprete uma conta secundária como piloto; reverter somente após verificar compatibilidade. Não usar DROP CASCADE, apagar filas ou restaurar backup sobre transações novas.

## Pendências
Manifesto/enrollment real, inventário efetivo de produção, integração de revogação com snapshot do receptor, migração final de piloto, instalação segura de Edge/VPS, diagnóstico no Control Center, testes completos de devolução e agrupamento entre contas, homologação de autorização de seis conexões e publicação. Estes arquivos não significam que a VPS foi modificada.

## Inventário de 16/12/2026
Os seis workflows de cd0366a passaram, inclusive retorno físico de rota agrupada. O banco real NÃO é o baseline CI: 52 vs 47 funções iFood, 96 vs 54 funções 99Food, 78 vs 65 triggers; 11 de 16 hashes críticos diferentes. Diferenças de versão PostgreSQL (17.6 vs 17.12) podem influenciar a representação; revisar definições e dependências, não presumir equivalência nem substituir funções. Todos os 251 registros de pendências agrupadas fornecidos pertencem a entregas/pedidos concluídos localmente (236 track uncertain, 1 verify_code acknowledged, 14 confirm/ready review). Preservar evidências; não reenviar nem reclassificar apenas pelo estado local. Dados em production_baseline_comparison.json; baseline_preflight.sql compara hashes, production_source_audit.sql exporta código localmente para revisão (não publicar código contendo segredos). Não há autorização de ativação ou migração final. Não executar schema_candidate no banco real.
