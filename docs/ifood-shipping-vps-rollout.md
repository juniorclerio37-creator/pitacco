# Shipping iFood — instalação e homologação na VPS

## Pré-condições

- PR #329, SHA final aprovado nos checks SQL, Control Center e regressões web.
- Backend oficial: https://api.pitacco.com.br. O Supabase Cloud anterior não é evidência de funcionamento da VPS.
- Confirmar no Developer Portal o Client ID do aplicativo de teste, os módulos Shipping/Events/Order e a loja de teste autorizada. Renovar o segredo que tenha sido exposto. Não enviar segredos no chat, logs ou vídeos.
- Não ativar comercialização Shipping. Não alterar as chaves de produção, distribuída ou o webhook de produção.
- A coleta de evidências do painel inicia/encerra apenas a sessão visual. O agendador compartilhado continua processando eventos.

## 1. Pré-verificação somente leitura

Usar o Compose efetivamente instalado, no diretório /opt/pitacco-supabase (confirmar). Com o checkout da revisão aprovada disponível, executar:

```bash
docker compose -f docker-compose.yml -f docker-compose.private.yml -f /root/pitacco-migration/docker-compose.integracoes.yml exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < /CAMINHO/DO/REPOSITORIO/supabase/ops/ifood-shipping-poll-diagnose.sql
```

A saída não inclui secrets, tokens ou o comando integral do cron. Confirmar um único job ativo de 30 segundos; verificar destino, execuções recentes e loja teste centralizada. O script versionado antigo de cron não deve ser executado cegamente. Se o destino estiver desatualizado, revisar o job existente e corrigir exclusivamente a URL após backup; manter a mesma identidade do job, fila, cadência e mecanismo de tickets. Não criar outro job.

## 2. Instalação antes da publicação

- Criar backup restrito do banco, arquivos das funções alteradas e configuração Compose; validar leitura e procedimento de restauração. Fazer ensaio em banco isolado, sem tráfego externo.
- Aplicar o overlay atualizado `docs/sql/integration-hub-partner-vault.sql`, que já contém sua própria transação, e a migration `supabase/migrations/20261208094500_ifood_shipping_test_poll_evidence.sql` dentro de transação com limites de lock/statement. Confirmar dependências e versões existentes antes de aplicar. Não criar histórico parcial de migrations.
- Verificar funções e grants; as RPCs de leitura criptografada e gravação de evidências são exclusivamente service_role. O navegador só consulta estado do cofre, reivindica autorização owner/AAL2 e usa Edge Functions.
- Instalar atomicamente os arquivos alterados de `ifood-orders`, `ifood-shipping`, `integration-vault-pilot` e os módulos compartilhados `ifood-shipping-vault-runtime.mjs` e `integration-partner-credential-probe.mjs`. Não sobrescrever outros arquivos, secrets ou configurações de produção. Validar roteador e health checks usando o procedimento VPS existente.
- Deixar as variáveis de ativação abaixo ausentes nesta etapa. Publicar somente o Control Center após backend e checks aprovados. Não há necessidade funcional de novo APK/instalador para este ajuste administrativo.
- Validar que pedidos iFood reais continuam chegando e que a tela de homologação lê os registros reais, sem novas chamadas de polling disparadas pelo navegador.

## 3. Cadastrar e ativar a credencial exclusivamente de teste

No Control Center, Integrações > iFood Sob Demanda > Credenciais, autenticar como proprietário com segundo fator, inserir o Client ID e o secret renovado do app de teste e testar/salvar. Registrar a revisão exibida; confirmar a identidade e a associação à loja no Developer Portal. OAuth sozinho não demonstra autorização Shipping ou ambiente de teste.

O cadastro não modifica a conta em uso. Após verificar que não existem operações de teste em andamento, o operador da VPS deve configurar nos dois serviços de teste, por meio do ambiente Compose efetivo e protegido:

- `IFOOD_SHIPPING_TEST_VAULT_CLIENT_ID`: ID exato do app de teste.
- `IFOOD_SHIPPING_TEST_VAULT_REVISION`: revisão exata gravada no cofre.

A chave mestra existente do cofre deve estar disponível ao runtime, com o mesmo ID; nunca copiá-la para o navegador. Confirmar que `IFOOD_PRODUCTION_CLIENT_ID`, `IFOOD_PRODUCTION_CLIENT_SECRET` e `IFOOD_DISTRIBUTED_CLIENT_ID` são configurados e que nenhum ID comercial coincide com o selecionado. Se a separação não puder ser demonstrada, interromper. Não trocar as variáveis `IFOOD_CLIENT_ID`, `IFOOD_CLIENT_SECRET` ou de produção. O webhook legado preserva a assinatura existente; a ativação é destinada ao polling e OAuth centralizado de teste, não à troca automática do webhook.

Recriar apenas o runtime necessário segundo o procedimento VPS, verificar saúde. A tela deverá mostrar Cofre protegido, revisão e Client ID esperados. Conferir o mesmo Client ID nos novos registros do worker; testar autenticação, iniciar coleta e confirmar no Developer Portal que as requisições são do aplicativo correto, espaçadas em 30 segundos quando saudáveis, com ACK após processamento. Backoff e falta de eventos não equivalem a sucesso de deduplicação. Executar os outros cenários separadamente e gravar as evidências oficiais.

## 4. Reversão

Se falhar, remover apenas as duas variáveis de seleção do cofre e recriar o runtime pelo procedimento estabelecido; isso retorna ao modo anterior, sem substituir as credenciais comerciais. Não revogar a conta anterior de produção. Se houver falha de instalação, restaurar os arquivos e a configuração anterior; avaliar a reversão SQL separadamente em vez de remover o cofre compartilhado ou descartar logs. Confirmar recebimento real de pedidos e não repetir automaticamente solicitações de entrega com estado incerto.

Nenhuma etapa desta lista foi executada na VPS por este documento. A publicação e a homologação oficial permanecem pendentes de confirmação real.
