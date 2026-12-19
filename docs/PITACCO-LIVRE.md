# Pitacco Livre — candidato de lançamento
Valor escolhido pelo lojista a partir de R$ 29,90 (sugestão R$ 59,90). Sem comissão Pitacco. 15 dias grátis apenas para novos clientes elegíveis. Preserva Flex e códigos internos.

## Arquivos
- `docs/sql/pitacco-livre-release-candidate.sql`: candidato transacional completo, baseado no diagnóstico da VPS. Não executar conjuntamente com a primeira proposta `pitacco-livre-billing-candidate.sql`, que foi superada.
- `docs/sql/pitacco-livre-release-candidate.test.sql`: regressão com cadastro, migração, valores e recontratação, no banco descartável.
- `docs/sql/pitacco-livre-production-fixture.sql`: somente ensaio; simula a expiração já ocorrida, não substitui a função real de expiração.
- `revisions/0.12/web/tests/backend/livre-rehearsal.mjs`: após restore, executar em banco descartável.

## Procedimento de publicação
1. Ensaio local e CI, inclusive testes de frontend.
2. Executar candidato na VPS dentro da transação, substituindo exclusivamente o COMMIT final por ROLLBACK. Conferir o catálogo efetivo, a preservação das duas lojas Flex e as assinaturas/privilegios das novas RPCs. Nenhum dado ou DDL persistirá. Confirmar que o esquema da VPS não possui outras regras de cobrança de preço fixo usadas pelo fluxo comercial.
3. Homologar em PostgreSQL 17 com fixtures ou ambiente de homologação; acompanhar lançamento coordenado: SQL e frontend, sem publicar um lado isolado.
4. Validar uma contratação real somente com consentimento do lojista no valor escolhido; nunca emitir fatura sintética de produção ou invalidar cobrança já emitida.

Alterações de valor são auditadas e efetivas a partir da próxima fatura não emitida. A primeira ativação, pagamento pré-pago e fluxo de expiração usam as proteções originais. O teste de recontratação cobre cenário já expirado; a expiração real deve ser verificada no ambiente de homologação.
