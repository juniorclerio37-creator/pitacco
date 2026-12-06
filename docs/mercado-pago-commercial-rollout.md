# Mercado Pago comercial — preparação da publicação #306

**Não aprovado para ativação em produção.** O pacote comercial é separado do piloto existente e do sistema de assinaturas Asaas.

## Ordem do ensaio

Usar uma cópia restaurada e isolada do banco real da VPS, sem cron, webhooks, integrações externas nem tráfego de clientes. Confirmar antes a presença das dependências OAuth e Pix piloto instaladas anteriormente, as regras de checkout vigentes, o cofre e a autorização por loja. Não reaplicar indiscriminadamente os SQLs anteriores.

O comando `node scripts/build-mp-commercial-rehearsal.mjs "$(git rev-parse HEAD)" /tmp/mp-commercial-rehearsal` gera um pacote com seis arquivos SQL ordenados, manifesto de hashes e transação terminada em ROLLBACK. Nunca executar o ensaio diretamente no banco de produção. Conferir que o SHA é a revisão aprovada no PR e que as três chaves comerciais permanecem desligadas. O pacote não é um instalador de produção.

## Sequência operacional

1. Inventariar o ambiente real, confirmar backup restaurável e ausência de instalação parcial. Validar o pacote em cópia isolada, incluindo pedidos existentes, outras formas de pagamento e permissões.
2. Validar a rota da Edge Function de checkout, a assinatura e persistência do webhook, o endpoint de renovação e os limites do Worker. O domínio oficial deve alcançar a VPS. Não compartilhar segredos. Manter todos os controles de liberação desligados.
3. Ensaiar a publicação coordenada das funções, SQL e painel sem habilitar cobranças. A publicação do frontend não deve preceder a instalação compatível do banco.
4. Validar uma conta autorizada e um pedido controlado, com pagamento confirmado, valor exato, uma única entrada no sistema e acompanhamento do cliente. Testar desconexão, expiração, cancelamento e recuperação. Não usar clientes reais para homologar.
5. Antes de liberar comercialmente, concluir reconexão e estorno integrado, verificar a rotação de autorização e a recuperação do piloto legado. Somente com evidência operacional registrar a aprovação. A integração permanece desligada.

## Bloqueios atuais

Sem acesso SSH confirmado, sem inventário/backup restaurado comprovado nesta etapa, sem ensaio real de renovação e pagamento comercial, sem estorno comercial integrado. Os testes de CI são evidência de código isolado, não evidência de instalação na VPS. A execução periódica é preparada em `supabase/ops/mercado-pago-renewal/` e continua desligada.

## Escopo restrito para homologação
A migração adicional `mercado-pago-commercial-rollout-scope.sql` restringe novas cobranças por ID da loja, com escopo global desabilitado por padrão. A instalação não inclui nenhuma loja na lista e não habilita nenhum flag de cobrança. Ensaiar em cópia isolada e aprovar antes de instalar exclusivamente esse SQL quando os seis anteriores já estiverem aplicados. Não reaplicar o pacote anterior. Só o operador de banco pode alterar o escopo; o lojista mantém seu controle de ativação individual, que não contorna a lista. Recuperação de pagamentos registrados permanece independente da disponibilidade de novas cobranças. Não habilitar escopo global antes da homologação completa.
