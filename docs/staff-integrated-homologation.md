# Ensaio integrado — funcionários, atendimento local e impressão Android

Revisão integrada c601927b2061596bf047f5fc2f2d0a8fd0ba0e15: seis workflows aprovados (site 47211222681, Windows 47211222650, Pedidos 47211222622, Control Center 47211222548, Entregador 47211222672 e verificação da release existente 47211222624). Isso comprova testes automatizados, não instalação na VPS nem impressão física.

## Inventário da VPS, sem alteração
Usar `docs/sql/staff-vps-preflight.sql` no serviço db existente. O resultado contém apenas versão PostgreSQL e presença de objetos. AUSENTE ou JA EXISTE exige revisão; o inventário não autoriza aplicar SQL. Não solicitar chaves, dados de clientes ou credenciais. Fazer backup e restaurar em ambiente independente antes de instalar.

## Ordem de ensaio
O histórico Flex já foi instalado na VPS: **não executar flex-rate-history.sql novamente**. O runner agora testa essa ordem real, com regressão Flex antes e depois dos overlays. Validar a nova execução antes de considerar o conjunto aprovado.

Em cópia isolada e previamente verificada, seguir a sequência do runner:
1. `device-print-independent.sql`
2. `staff-access-proposals.sql`
3. `staff-kitchen-access.sql`
4. `staff-invitations.sql`
5. `staff-orders-only-scope.sql`
6. `staff-order-modifiers.sql`
7. `staff-cash-pickup.sql`
8. `staff-counter-anonymous.sql`
9. `staff-counter-external-payments.sql`
10. `shared-pos-anonymous-counter.sql`
11. `waiter-shared-pos.sql`
12. `local-service-foundation.sql`
13. `local-service-launch.sql`
14. `local-service-overview.sql`
15. `local-service-close.sql`
16. `local-service-priced-close.sql`
17. `local-service-history.sql`
18. `local-service-optional-service-fee.sql`
19. `pos-identified-counter.sql`
20. `local-service-cashier-guard.sql`

Não executar este roteiro diretamente em produção. Não instalar print-windows-return-priority.sql (decisão substituída). Não alterar filas, chaves Firebase, webhooks, cron, Asaas ou iFood reais. Preparar Supabase de homologação separado, sem dados pessoais reais, e site homologacao.pitacco.com.br. Build oficial mantém VITE_PITACCO_STAFF_STAGING=0; build isolado ativa a flag. O debug usa pacote .teste, aponta somente ao domínio de homologação, e não registra push de produção.

## Testes físicos obrigatórios
- Conta garçom: somente Novo Pedido, balcão e mesa/comanda; rejeitar entrega, retirada, agendamento; conferir que não vê lista, dados financeiros ou outras lojas.
- Lojista: abrir mesa, lançar itens, fechar no caixa sem 10% e com taxa opcional; conferir valores, estoque, comissão e ausência de segunda cobrança; testar duplo clique e tentativas sem autorização.
- Balcão identificado e sem cliente: método presencial habilitado, confirmação efetiva, sem taxa de serviço.
- Android: imprimir 58/80 mm em Bluetooth e Wi-Fi; setores independentes; pedidos antigos não imprimem; segunda via somente quando solicitada; Windows existente mantém configuração. Repetir com Android único e dois dispositivos, cancelamento e desconexão.
- Revogar funcionário enquanto conectado e verificar bloqueio imediato de ações no servidor.
- Não usar APK oficial assinado para este ensaio: ele aponta para produção. Usar artefato Pitacco-Pedidos-Android-teste após preparar o domínio isolado.

Liberação final depende do ensaio VPS, revisão de acesso e evidência física. Sem alteração de produção.

## Verificação 03/12 — ambiente real
O operador confirmou inventário somente leitura no PostgreSQL 17.6: 15 dependências presentes, seis objetos de staging ausentes. Não reaplicar o histórico de taxas. A revisão 5690343 corrigiu o conflito de fechamento Flex e passou no PostgreSQL 17, com alíquotas de 2%, 3% e 4%. A homologação em navegador/Windows ainda estava em andamento na última consulta.

### Gerador de ensaio único (não instala)
`node scripts/staff-homologation-bundle.mjs > /tmp/pitacco-staff-rehearsal.sql` gera um script de ensaio com uma transação e ROLLBACK final. Só admite banco chamado `pitacco_staff_homolog`, com esquema compatível, baseline Flex e nenhuma linha de lojas, pedidos ou usuários. A conexão deve ser para uma instância PostgreSQL isolada, sem serviços, jobs, webhooks ou integrações da produção; o nome do banco por si só não prova isolamento. Executar com psql -X -v ON_ERROR_STOP=1. Não executar no serviço db oficial. O gerador não cria a instância nem restaura o esquema. Após PASS e rollback, ainda são necessários ensaio com dados exclusivamente fictícios, testes físicos e aprovação de publicação. Nenhuma credencial ou cópia de clientes deve ser incluída.
