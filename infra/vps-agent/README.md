# Pitacco VPS Agent v1

Canal privado separado do repositório público. Sem porta aberta, sem runner com execução arbitrária de comandos e sem acesso remoto direto ao Docker ou ao banco. Agente Python sem dependências externas, usuário de serviço sem login; broker local de privilégios com operações fixas e scripts aprovados localmente. O token é exclusivamente do repositório privado de controle (Issues read/write, Metadata read). Não use token classic ou acesso ao código/Actions.

## Instalação

Em uma VPS autorizada, baixar os arquivos agent.py, broker.py e install.sh de um commit revisado e fixo, conferir os hashes, executar install.sh como administrador. O instalador cria ou verifica o repositório privado pitacco-vps-control e solicita um token refinado sem eco. O token fica root-only e chega ao serviço via LoadCredential do systemd. Ele cria uma issue privada, valida o broker, instala e ativa somente o serviço do agente. Nenhum serviço do Pitacco é reiniciado. Repositório privado e issue permanecem se a instalação local falhar; não excluir automaticamente dados remotos.

É necessário também conceder ao conector GitHub acesso a esse repositório privado, se desejar enviar comandos pelo ChatGPT/Codex. O agente só aceita comentários novos do ID numérico do proprietário, dentro da janela de 15 minutos, na issue configurada. Não executa comentários antigos ou editados. O SQLite impede reexecução automática após falha; resultado incerto exige conferência. O agente não atualiza a si mesmo.

## Operações

Comentários novos na issue de controle:

- /pitacco-vps health — estado de serviços e containers selecionados, espaço livre.
- /pitacco-vps 99food — métricas agregadas de fila/credencial/journals sandbox, sem dados de pedidos.
- /pitacco-vps logs — contagem aproximada de marcadores do journal, não o conteúdo dos logs.
- /pitacco-vps restart-test — reinicia somente o timer sandbox, não mata o processador em execução.
- /pitacco-vps backup — pg_dump lógico local, sem exportar credenciais nem enviar o backup ao GitHub. Não inclui volumes, armazenamento, roles globais ou configurações. Cooldown de uma hora e verificação de espaço. Configure retenção e backup externo criptografado separadamente.
- /pitacco-vps job NOME SHA256 — execução única de script previamente aprovado por administrador local.

## Extensões e deploy

Cada nova rotina privilegiada requer revisão e aprovação local: criar um script autocontido, com comandos fixos, escopo, checagens, backup, rollback e testes, validar seu conteúdo e instalar como root em /etc/pitacco-vps-agent/jobs/NOME.sh (root:root, 0700). Calcular sha256sum desse arquivo. Enviar comentário com nome e digest exatos. O broker valida diretório, proprietário, permissões, nome e hash; consome o digest uma única vez ANTES da execução. Não aceita argumentos arbitrários, nem downloads ou código diretamente do comentário. Logs de jobs ficam locais e protegidos. Um job pode ser uma implantação, migração, restauração ou reinício autorizado; **não há ainda um job específico de implantação ou rollback do Pitacco incluído nesta versão**. Scripts devem preservar as demais lojas, iFood e demais integrações. Um timeout ou falha não autoriza reenvio cego.

Para desativação de emergência: systemctl disable --now pitacco-vps-agent.service; revogar o token no GitHub. Não desative os serviços do Pitacco. Não reutilize o token em outros projetos. Revise as permissões periodicamente.

Não publicar logs brutos, segredos, informações de clientes ou dados financeiros em issues, mesmo privadas. Se o repositório ficar público, o agente interrompe o processamento. Não conceda acesso a terceiros ao repositório de controle.
