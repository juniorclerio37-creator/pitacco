# Flex — publicação segura na VPS

O bundle oficial usa https://api.pitacco.com.br. O Supabase hospedado anterior não deve ser usado como evidência financeira da VPS. As consultas anteriores de R$ 5,20 e R$ 5,76 referem-se apenas ao banco antigo. A revisão f5ee4ba passou nos testes PostgreSQL e Windows; consultar CI completo antes de integrar.

## Etapas

1. Confirmar acesso autorizado ao banco da VPS. A documentação de homologação Android registra o diretório /opt/pitacco-supabase, serviços Compose e PostgreSQL 17; verificar se ainda correspondem ao servidor real. O conector Supabase hospedado não é acesso SSH à VPS.
2. Executar docs/sql/flex-vps-preflight.sql no serviço db via psql com ON_ERROR_STOP=1. A consulta é somente leitura. Se não houver exatamente o estabelecimento esperado, ou as dependências estiverem ausentes, interromper e reconciliar o ambiente. Se os quatro indicadores de instalação estiverem true, não executar de novo a migração. Se estiverem parcialmente true, interromper.
3. Realizar backup seguro do banco e ensaio preferencialmente numa cópia isolada, sem webhooks, cron ou cobranças. Validar que a fatura anterior e valores de pagamento não foram alterados. A migração não executa faturamento.
4. Para ensaio transacional, enviar ao psql, na mesma conexão: BEGIN; SET LOCAL lock_timeout='5s'; SET LOCAL statement_timeout='60s'; conteúdo de supabase/migrations/20261203143000_flex_commission_exact_scope.sql; conteúdo de docs/sql/flex-vps-verify.sql; ROLLBACK;. A verificação de períodos legados é destinada a esse instante de instalação, antes de novas faturas. Não usar como verificador permanente após faturamento.
5. Somente após ensaio e autorização de publicação, aplicar em transação equivalente com COMMIT, registrar a migration na história pelo procedimento estabelecido para a VPS, consultar novamente o preflight e publicar o painel aprovado. Não iniciar faturamento manual ou alterar cron para testar.
6. Validar no painel autenticado da loja de teste: valor acumulado igual ao servidor, atualização após pedido elegível e cancelamento, reconexão e fallback de 30 segundos, mudança de semana e faturas anteriores. A publicação do Worker anterior entregou o bundle correto, mas falhou na verificação da prévia social da loja demo; verificar essa condição separadamente e não omitir o teste.

## Exemplo de preflight (somente leitura)

A partir de um checkout local que contenha a branch, com o diretório de trabalho do Compose confirmado:

```bash
cd /opt/pitacco-supabase
docker compose -f docker-compose.yml -f docker-compose.private.yml -f /root/pitacco-migration/docker-compose.integracoes.yml exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < /CAMINHO/DO/REPOSITORIO/docs/sql/flex-vps-preflight.sql
```

Substituir /CAMINHO/DO/REPOSITORIO pelo caminho real; não inserir credenciais nem compartilhar dados de clientes. A publicação ainda não foi realizada.

## Registro de instalação manual — 03/12/2026
- VPS PostgreSQL 17.6, ensaio transacional PASS seguido de ROLLBACK às 12h01 (Brasília).
- Operador confirmou backup criado e catálogo legível, verificação PASS e COMMIT às 12h03. Migration `20261203143000_flex_commission_exact_scope.sql`, revisão `e7f4ed0ea702b00a163a786e6406cbd0c3063e7c`. Após commit: três pedidos, base R$ 65,70, comissão R$ 1,31, zero pendências. Antes: R$ 44,71 / R$ 0,89. Não reexecutar a migration.
- PR #267 integrado em `ad7a7902bfe32e22a7cf9ef759e261d512d69740`. Workflow 47134090952 confirmou o bundle oficial atualizado na Cloudflare, mas falhou na etapa final de prévia social da loja demo.
- Consulta VPS às 12h14 confirmou ausência de `supabase_migrations.schema_migrations`, publicação Realtime de orders e deliveries, loja acaidolinho habilitada e acai-do-linho-demo desabilitada. Este documento registra a instalação manual; não afirma que exista histórico SQL automatizado. Não criar ou preencher um histórico Supabase parcial sem inventário completo das migrações anteriores.
- O teste de prévia deve exigir identidade da loja oficial e ausência de metadados personalizados na demo desabilitada. Não reativar a demo apenas para satisfazer o teste. Teste autenticado da atualização da comissão ainda pendente.
