# Monitoramento preventivo — fase 1

A coleta é passiva: usa `systemctl show` em 13 pares de unidades conhecidos e grava somente nomes lógicos, estados enumerados e um timestamp. Não lê journal, credenciais, identificadores de pedidos/contas ou tokens. Não reinicia serviços, não força renovação, não reenvia pedidos e não altera configurações existentes. Um timer inativo pode ser intencional; o painel o sinaliza, sem retomar por conta própria.

O Control Center consulta dados agregados exclusivos do proprietário: ações 99Food recentes em fila há mais de 2 min, em revisão/incertas e entregas próprias prontas sem alocação nas últimas 24h. Snapshot ausente/antigo (>3 min) significa não confirmado. Estados de temporizador não são evidência de disponibilidade externa, de cumprimento de intervalos de execução ou de autenticação válida. Monitorar vencimento de tokens, inbox, filas de impressão e instâncias individuais de contas requer os contratos reais, em outra etapa.

## Instalação controlada (VPS self-hosted)

Após CI e conferência do esquema real, aplicar `docs/sql/marketplace-runtime-health-v2.sql` via psql com ON_ERROR_STOP. O SQL é aditivo, com RLS, nenhuma tabela pública nova e RPC owner-only. Confirmar que existem as tabelas/colunas das ações e entregas utilizadas antes de ativar. Instalar os arquivos Python e unidades de `infra/multilojas` no diretório habitual, root:root, executar os testes Python antes de copiar. Executar uma amostra manual do novo worker; exigir a mensagem `PITACCO_MARKETPLACE_HEALTH_SNAPSHOT_OK`. Recarregar definições systemd com daemon-reload e habilitar somente `pitacco-marketplace-runtime-health.timer`. Não reiniciar os serviços ativos. Testar a consulta no Control Center como administrador, e confirmar uma observação seguinte. Se houver falha, desabilitar somente o novo timer; não mexer nas integrações atuais.

A instalação e a validação em conta real não fazem parte da compilação/CI. Sem autenticação adicional; usa a sessão owner existente.
