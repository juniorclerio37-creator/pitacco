# Renovação automática de autorização Mercado Pago (etapa isolada)

Objetivo: o lojista autoriza sua conta uma vez via OAuth, sem copiar credenciais nem realizar teste de cobrança no card de formas de pagamento.

## Base implementada

- `refreshMercadoPagoProductionToken` solicita o grant oficial `refresh_token` em `https://api.mercadopago.com/oauth/token`, exclusivamente no servidor.
- Aceita apenas resposta de produção, com a identidade da conta original e os escopos exigidos. Retorna ambos os tokens rotacionados e a nova expiração.
- Não repete uma chamada ambígua, não divulga detalhes de erro do provedor e não expõe credenciais ao navegador.
- Os testes utilizam respostas fictícias e não realizam chamadas reais.

Referência: https://www.mercadopago.com.br/developers/pt/docs/security/oauth/renewal

## Requisitos antes de ligar a renovação

1. Criar uma reivindicação durável e exclusiva de renovação por loja/revisão. Selecionar autorizações próximas do vencimento, com margem de segurança (proposta: sete dias), e revalidar a loja habilitada e as credenciais de plataforma vigentes. A tarefa roda com autorização de serviço, independentemente da sessão do lojista.
2. Abrir o envelope criptografado com o contexto da loja e da revisão; conferir identidade e escopo; trocar o token apenas após registrar a tentativa. Guardar os dois novos tokens no cofre, com nova revisão, e publicar a expiração e o ponteiro ativo numa transação com comparação da revisão anterior.
3. Migrar de forma explícita a restrição atual `credential_revision=1` e as rotinas que vinculam tentativas Pix à revisão original. Manter a identidade da conta e o histórico imutáveis; conciliar pagamentos antigos usando a credencial vigente somente após verificar que pertence à mesma loja e ao mesmo recebedor. Não perder a capacidade de consultar pagamentos iniciados antes da rotação. Não reemitir Pix.
4. Testar concorrência, queda entre chamada e persistência, revogação, token expirado e notificações de pagamentos em andamento. Se o resultado da troca for ambíguo, bloquear repetição automática; sinalizar revisão segura sem perder o histórico. Se a autorização for revogada ou não puder ser recuperada, oferecer nova autorização oficial, sem exigir credenciais manuais.
5. Instalar e testar no ambiente piloto, com controle de ativação independente. Somente depois configurar a tarefa periódica e ampliar a disponibilidade mediante aprovação.

A margem de sete dias é uma proposta operacional, não exigência do provedor. Nenhuma tarefa periódica, endpoint de renovação, migração, pagamento ou mudança de credencial em produção é ativada por esta etapa.
