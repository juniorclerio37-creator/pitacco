# Expiração Fixo — implantação controlada na VPS

**Candidato de revisão; não executar em produção antes dos checks finais.**
A publicação anterior do Admin inclui alterações de iFood #329 que devem ser
preservadas. Não restaurar o diretório compartilhado de Edge Functions inteiro.

## Regras

- Ao fim de 48 horas após o vencimento, cancelar somente a cobrança Fixo
  efetivamente não liquidada. O novo contrato segue o catálogo vigente; não
  concede novo teste ou cortesia. Não apaga dívidas anteriores.
- O job comercial existente expira cobranças exclusivamente locais. Para
  reservas Asaas, o worker de serviço reivindica uma fatura por execução,
  valida o identificador externo, cliente, valor, estado e exclusão confirmada.
- Uma tentativa DELETE fica registrada antes da requisição. Timeout não autoriza
  novo DELETE; reconciliação posterior consulta o estado real.
- Reserva sem ID: consultar a referência externa. Nenhum resultado, resultado
  múltiplo, comprovante, estorno ou outra divergência exige conciliação.
- Pagamento confirmado durante a expiração segue o fluxo normal de liquidação.
- Cobranças canceladas não são consideradas pagas. Faturas de períodos pagos
  e respectivas liquidações permanecem inalteradas.
- Não restaurar uma cobrança expirada no painel Asaas. Um pagamento externo
  tardio/divergente exige conciliação financeira antes de alterar a cobertura.

## Pré-requisitos

1. Verificar CI PostgreSQL e teste do adapter, ensaiar SQL em cópia isolada da
   VPS e conferir as definições reais dos RPCs. O SQL de staging está em
   docs/sql/admin-store-plan-change.sql; aplicar transacionalmente com
   ON_ERROR_STOP=1 somente após a revisão. Confirmar que a regra vigente
   de comissões e o cron de cobrança comercial estão preservados.
2. Backup das definições SQL alteradas, grants, e arquivos reais da função
   pitacco-asaas-commercial-pix. Não substituir arquivos iFood nem a
   configuração dos webhooks. Conciliar diferenças locais da função Asaas
   antes de substituir index.ts; copiar também expire-payment.mjs.
3. Publicar o frontend somente após o backend responder aos RPCs novos.
   O worker fica bloqueado por padrão. A variável
   PITACCO_FIXO_EXPIRY_WORKER_ENABLED=true deve ser acrescentada à
   configuração persistente do serviço functions apenas após homologação
   do cancelamento em ambiente isolado. Não trocar ASAAS_ENVIRONMENT,
   ASAAS_API_KEY ou outras credenciais de produção.
4. Instalar o runner revisado em /usr/local/sbin/pitacco-fixo-expiry.py,
   proprietário root:root, modo 0700, executar sem --run para verificar a
   configuração sem enviar requisição. Validar autenticação do gateway e
   execução controlada antes de ligar o timer.

## Timer sugerido (após autorização de rollout)

Arquivo /etc/systemd/system/pitacco-fixo-expiry.service:

```ini
[Unit]
Description=Pitacco - reconciliar uma cobranca Fixo expirada
After=docker.service network-online.target
[Service]
Type=oneshot
User=root
ExecStart=/usr/bin/python3 /usr/local/sbin/pitacco-fixo-expiry.py --run
TimeoutStartSec=90
UMask=0077
```

Arquivo /etc/systemd/system/pitacco-fixo-expiry.timer:

```ini
[Unit]
Description=Pitacco - verificar expiracoes Fixo
[Timer]
OnBootSec=2min
OnUnitInactiveSec=1min
Unit=pitacco-fixo-expiry.service
[Install]
WantedBy=timers.target
```

O timer não é instalado automaticamente por esta revisão. A periodicidade
de um minuto limita o atraso de detecção, mas filas, indisponibilidade
externa e casos que exigem conciliação podem adiar a efetiva exclusão.
Não considerar a nova seleção de plano liberada até o banco confirmar o
encerramento da cobrança e do contrato anterior.

Para interromper: desabilitar o timer, aguardar a execução ativa, remover a
flag de habilitação do runtime e verificar a fila antes de restaurar código.
Não desfazer os registros de exclusão externa já confirmados.
