# Pitacco Livre — implementação em preparação

Decisão comercial: substituir o Completo Fixo por Pitacco Livre. Valor mensal mínimo R$ 29,90; R$ 59,90 sugeridos; entrada em centavos inteiros, sem teto comercial (respeitando limites técnicos do provedor e do armazenamento). As mesmas funcionalidades para todos. Sem comissão no Livre. Quinze dias de teste para novos clientes elegíveis. O Flex existente permanece integralmente inalterado.

## Primeira etapa (candidata, não instalada)
- SQL em `docs/sql/pitacco-livre-billing-candidate.sql`: usa o valor da proposta contratada para emissão mensal e o valor da fatura efetivamente emitida para conciliação e atualização da assinatura. Mantém o código interno `complete` e o fluxo Asaas comercial. O webhook de assinaturas antigas continua inalterado.
- Teste SQL em `docs/sql/pitacco-livre-billing-candidate.test.sql`: mínimo, centavos, duplicidade de emissão, valor divergente, confirmação e cobertura. Executar somente no banco descartável.
- Sem alteração no catálogo atual, front-end, contratos ou implantação nesta etapa.

## Bloqueadores de publicação conjunta
1. Comparar funções reais do banco autogerenciado com o GitHub. O cadastro chama `pitacco_public_plan_offer`; o painel chama funções de nova contratação e administração que não aparecem nas migrações versionadas. É necessário recuperar suas definições reais antes de modificar os endpoints.
2. Confirmar que não existem contratos mensais vigentes ou cobranças emitidas que exigem preservação (a informação comercial é que nenhuma loja está no Completo).
3. Versionar o catálogo ativo preservando integralmente a oferta Flex, registrar a escolha explicitamente na contratação, em todas as entradas (cadastro, migração do Flex e nova contratação, inclusive administração), bloquear clientes legados que tentem contratar o Livre sem confirmar o valor.
4. Permitir alteração futura mediante autenticação de gestor e auditoria: nunca alterar fatura já emitida. Se a fatura do próximo ciclo já estiver emitida, aplicar após esse ciclo e informar a data de vigência antes de confirmar.
5. Exibir valor mínimo, sugestões e entrada personalizada no cadastro, no painel, no site, no Super Admin e nos termos; não publicar nenhuma dessas telas separadamente.
6. Validar a oferta, segurança por loja, cadastro, quinze dias de teste, primeira cobrança, renovação, ajuste de valor, Asaas, bloqueio/desbloqueio, cancelamento, Fluxo Flex e compatibilidade de builds.
7. Liberar de forma coordenada; manter plano de rollback que nunca invalide pagamentos ou cobranças já emitidas.

## Levantamento de produção (somente leitura)

Em uma sessão PostgreSQL autenticada na VPS, executar:
```sql
begin read only;
select revision from public.pitacco_plan_catalog_signal where singleton;
select plan_code,count(*) filter(where valid_until_at is null or valid_until_at>now()) as vigentes
 from pitacco_private.commercial_contracts group by plan_code;
select n.nspname,p.proname,pg_get_function_identity_arguments(p.oid) as args,
 pg_get_functiondef(p.oid) as definition
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname in ('public','pitacco_private') and p.prokind='f'
 and p.proname in ('pitacco_public_plan_offer','pitacco_register_store_plan',
 'pitacco_merchant_plan_options','pitacco_request_plan_change','pitacco_merchant_confirm_plan_change',
 'pitacco_owner_confirm_plan_change','pitacco_owner_plan_options_for_store',
 'pitacco_fixo_reselection_options','pitacco_confirm_fixo_reselection',
 'schedule_requested_contract','ensure_fixo_prepaid_invoice',
 'fixo_prepaid_manual_confirmed','pitacco_store_subscription_status',
 'pitacco_merchant_subscription_details')
 order by n.nspname,p.proname,args;
rollback;
```
Não exportar credenciais, tokens, informações de clientes ou dados de pagamento.
