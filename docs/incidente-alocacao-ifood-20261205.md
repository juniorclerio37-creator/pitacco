# Incidente operacional — alocação automática e confirmação iFood (05/12/2026)

Produção usa api.pitacco.com.br (VPS self-hosted). Não alterar o projeto Supabase hospedado legado. Não executar pedidos artificiais na loja real.

## Antes de alterar
No banco da VPS, com backup e staging isolado, inspecionar:
```sql
select now(), max(created_at) from public.orders;
select extname from pg_extension where extname='pg_cron';
select pg_get_functiondef('pitacco_private.group_auto_one(uuid)'::regprocedure);
select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure);
select pg_get_functiondef('public.pitacco_ifood_driver_result(uuid,uuid,text,boolean,boolean)'::regprocedure);
```
Se pg_cron estiver instalado, verificar `select jobid,jobname,schedule,active from cron.job where jobname='pitacco-geographic-auto-dispatch';` e últimos erros do job em cron.job_run_details. Conferir se existe scheduler equivalente na VPS antes de reativar ou cadastrar job (não duplicar). Verificar lojas com modo automatico/misto, entregadores próprios ativos/disponíveis e pedidos prontos sem alocação, sem exibir dados pessoais.

## Alocação
Aplicar o patch já existente `docs/sql/automatic-dispatch-idle-without-gps.sql` após confirmar as definições; ele libera somente a primeira parada de entregador próprio online e ocioso sem GPS recente, mantendo GPS obrigatório no agrupamento. Rodar `revisions/0.12/web/tests/backend/dispatch-idle-without-gps.test.sql` somente no staging. Se o job canônico estiver desativado sem scheduler substituto, reativar com `select cron.alter_job(job_id:=<id confirmado>,active:=true);`. Se ausente, após confirmar pg_cron, usar o agendamento já previsto em `supabase/migrations/20261125235433_priority_tracking_and_geographic_dispatch_schedule.sql` (somente o bloco cron). O painel agora tenta a RPC autorizada de alocação imediatamente depois de marcar pronto; o banco mantém o modo manual, reserva de parceiros, bloqueios, limites e prioridade dos próprios. Não mudar modo das lojas.

## Confirmação iFood
Aplicar `docs/sql/ifood-confirmation-reconcile-vps.sql` no staging e depois na VPS. A função de resultado aceita a corrida de CONCLUDED apenas após resposta valid:true, sem rebaixar status ou repetir ganhos; a nova RPC de leitura permite ao próprio entregador consultar exclusivamente o status terminal de sua entrega. Não dar baixa por simples ausência da lista. Não repetir PIN nem concluir pedidos cancelados. Publicar a interface após a RPC estar disponível. Testar PIN inválido, válido, evento antes da resposta, resposta perdida e uma entrega de outro entregador (false). Conferir os dois pedidos reportados com o operador, sem reenviar o código.

A verificação em ambiente real exige acesso à VPS e os logs da operação. Não considerar merge no GitHub como evidência de correção no servidor.
