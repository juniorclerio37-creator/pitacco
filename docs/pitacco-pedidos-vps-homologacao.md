# Pitacco Pedidos — homologação VPS (sem ativação automática)

A VPS existente usa Supabase self-hosted em /opt/pitacco-supabase, com arquivos Compose docker-compose.yml, docker-compose.private.yml e /root/pitacco-migration/docker-compose.integracoes.yml. Confirmar os serviços atuais antes de aplicar mudanças. A revisão 667ae50f717476f3200a32e4ae8efdeda6d4dc2e passou em todos os workflows PR: 47074164849, 47074164973, 47074164870 e 47074164815. Não é evidência de execução na VPS nem de impressão física.

## 1. Inventário somente leitura
Executar docs/sql/pedidos-vps-preflight.sql com psql via serviço db, usando os três Compose existentes. Não compartilhar saída de env, docker inspect, chaves de serviço, JWTs ou dados de clientes. Se funções de base estiverem ausentes, parar: não aplicar somente migrações Android sem verificar a cadeia de migrations real.
A ausência dos objetos android_print_* e merchant_push_* é esperada antes da instalação.

## 2. Backup e ensaio isolado
Operador VPS deve validar espaço, criar backup seguro do banco com pg_dump e restaurar em ambiente de staging isolado (sem cron, webhooks ou pagamentos reais). Conferir versão PostgreSQL e dependências reais. Aplicar em ordem as migrations 20261203002000_mobile_print_device_lock.sql e 20261203003000_merchant_order_push.sql somente após confirmar a migration 20261203001000_print_current_orders_only.sql e todas as dependências. Não presumir que as migrations da branch já chegaram à VPS.
Não habilitar pitacco_private.android_print_pilot nem pitacco_private.merchant_push_settings.enabled. Verificar privilégios e regressão de Windows, loja e iFood.
Não reiniciar serviços de produção nem mexer em cron existente para realizar o inventário.

## 3. Firebase
No projeto Firebase já utilizado pelo Pitacco, cadastrar um aplicativo Android adicional cujo applicationId seja br.com.pitacco.pedidos. Não gerar nova chave de conta de serviço e não substituir configuração do entregador.
Obter google-services.json específico do novo pacote e cadastrá-lo como segredo de repositório PITACCO_PEDIDOS_GOOGLE_SERVICES_JSON. A configuração debug (.teste) exige cadastro separado se necessário. O arquivo de conta de serviço existente permanece somente no servidor. Validar projeto e token antes de configurar scheduler separado de merchant-order-push, com autenticação distinta de entregadores. O preflight OAuth não reivindica a fila.

## 4. Piloto e publicação
Somente após validar staging e deploy das dependências, instalar APK assinado de teste num aparelho autorizado, com loja de teste. Testar: impressão 58/80mm Bluetooth e Wi-Fi; pedido novo e pedido antigo; Windows vinculado online/offline; segunda via; dois dispositivos; perda de ACK; cancelamento; novos pedidos iFood e próprios; notificações primeiro plano/segundo plano e troca de loja/logout; impressão automática só quando app visível. Notificação FCM não implica garantia de entrega após parada forçada do Android.
Não publicar a release estável ou ligar o piloto da loja real antes de aprovação física e evidência VPS. Concluir scheduler e renovação de registro antes da homologação do push. Não usar a loja oficial para criar pedidos fictícios.

## 5. Evidência de instalação e compilação candidata
Em 03/12/2026 o operador confirmou por Termius backup legível, PostgreSQL 17.6, simulação com rollback e COMMIT das duas migrations, com zero lojas Android habilitadas e push false. O arquivo Firebase contém o projeto pitacco-f30dd e o pacote br.com.pitacco.pedidos; o operador confirmou cadastrar o segredo no GitHub. O workflow gera artefato assinado para homologação somente na branch autorizada do próprio repositório; não cria release no PR. Configuração Firebase obrigatória, validada e filtrada para o pacote lojista. Ainda necessário validar assinatura, frontend da rota no ambiente de teste, scheduler dedicado na VPS, registro/renovação e testes físicos antes de publicação oficial.

## 6. Remetente Vault na VPS
O operador confirmou a existência de pitacco_fcm_managed_account e RPC pitacco_firebase_runtime_account() retornando jsonb, com EXECUTE exclusivo do service_role entre as três roles consultadas. O remetente lojista autentica um bearer dedicado gerado pelo script docs/sql/pedidos-vps-push-auth.sql, carrega a conta por essa RPC só após autorização, valida projeto pitacco-f30dd e não reivindica fila durante preflight. Instalar apenas diretório merchant-order-push no volume de functions, confirmar roteamento e preflight antes de criar cron ou habilitar. Não modificar o courier-push, seu bearer ou cron. Revisar a forma de retorno da conta se preflight não confirmar credenciais.
