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

## Preparação da execução periódica na VPS

O worker, o endpoint interno e o ledger de renovação estão implementados em código e têm testes automatizados. A renovação usa uma autorização durável por revisão, com publicação atômica do envelope renovado. Não depende de uma sessão aberta no painel.

Arquivos operacionais em `supabase/ops/mercado-pago-renewal/`:
- `tick.sh`: chamada POST sem corpo e sem segredo em argumentos de processo ou logs.
- `pitacco-mp-oauth-renewal.service` e `pitacco-mp-oauth-renewal.timer`: execução de uma loja por minuto, com isolamento do processo.
- `preflight.sql`: consulta de contagens e chaves de liberação, sem dados pessoais.

Instalação somente após confirmar o ambiente real e a versão aprovada. Não utilizar o Supabase hospedado anterior como evidência da VPS. O endpoint precisa estar acessível pelo gateway local autorizado ou pelo domínio oficial, sem abrir acesso direto ao banco.

1. Validar PostgreSQL, instalação dos SQLs em ambiente isolado, chave de criptografia existente e implantação da Edge Function `integration-mercado-pago-oauth-renewal`. Manter o flag SQL de renovação e o checkout comercial desativados.
2. Criar a chave exclusiva do agendador no ambiente administrativo seguro. Configurar a mesma chave no ambiente da Edge Function (`PITACCO_MP_OAUTH_RENEWAL_SCHEDULER_KEY`) e no arquivo root-only `/etc/pitacco/mp-oauth-renewal.env` (0600). Não exibir, enviar por chat ou versionar o arquivo. Configurar `PITACCO_MP_OAUTH_RENEWAL_URL` com o endpoint verificado e `PITACCO_MP_OAUTH_RENEWAL_TIMER_ENABLED=false`. A função usa `PITACCO_MP_OAUTH_RENEWAL_ENABLED=false` inicialmente.
3. Instalar os arquivos do serviço e timer nos diretórios padrão do systemd e o script executável em `/usr/local/libexec/pitacco-mp-oauth-renewal-tick`. Validar a sintaxe com `bash -n` e `systemd-analyze verify`. Recarregar o systemd. Não habilitar o timer nessa etapa.
4. Verificar o preflight e o comportamento desativado. Em ambiente de homologação, testar a chamada autorizada sem candidatos e o bloqueio de chamada sem autorização. A prova de rotação real depende de uma conexão autorizada para teste.
5. Só após aprovação operacional, configurar os controles de renovação e iniciar o timer. A liberação do Pix comercial permanece independente. Monitorar a unidade com systemctl e as contagens do preflight. Uma tentativa ambígua permanece bloqueada para revisão; não apagar o ledger nem repetir o grant para destravar.

O timer é uma proposta de execução a cada minuto, suficiente para processar candidatos antecipadamente e limitar a carga. A preparação não instala nem ativa serviços na VPS. A loja piloto legada continua excluída da renovação automática até validar sua recuperação histórica; reconexão segura após revogação e estorno comercial continuam pendentes.
