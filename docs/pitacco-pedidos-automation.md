# Pitacco Pedidos — requisitos da operação compartilhada

- A configuração de alocação (manual, automática, mista), limite automático por rota, validações de agrupamento e realocação pertencem à loja. Reutilizar Operations, Pedidos e DeliveryDialog, com RPCs existentes. Preservar a confirmação explícita das exceções manuais já autorizadas pela política.
- Windows vinculado permanece responsável pela fila automática, mesmo offline. Não fazer failover automático. Sem Windows vinculado, permitir selecionar um único Android responsável, mediante transferência explícita e resolução dos trabalhos pendentes/incertos.
- Aceite automático é política central do backend; os dispositivos apenas configuram a política, não executam um segundo consumidor de aceite.
- Impressão Android: implementar transporte Bluetooth Classic ESC/POS e Wi-Fi ESC/POS para modelos compatíveis, testar impressora e largura. Compartilhar a fila e IDs de trabalhos, nunca gerar outro trabalho automático por dispositivo. Revalidar pedido, titularidade do dispositivo e estado antes de enviar. Não repetir envio incerto; segunda via somente por ação explícita.
- Segunda via Android deve ser independente da fila automática Windows, identificada como segunda via e sem acionar nova impressão naquele computador.
- Sino e gravação oficial do Windows, uma sequência por novo pedido em cada dispositivo, sem alertas históricos; validar funcionamento em segundo plano separadamente.
- Publicar APK estável assinado no painel Aplicativos e Downloads apenas após validação do app, backend e impressoras reais.

A interface inicial e o catálogo foram adicionados. Transporte Android, exclusividade de automação e alertas nativos acima são requisitos pendentes, não funcionalidades já homologadas.

Implementação parcial adicional: alerta em primeiro plano com o mesmo sino original e arquivo de voz aprovado do Windows, fila sequencial por ID e botão de teste. Monitoramento nativo em segundo plano e teste em aparelho físico continuam pendentes. A impressão permanece bloqueada no Android nesta etapa.

Etapa candidata de integração: transporte ESC/POS Bluetooth clássico pareado e TCP local 9100, configuração por loja e setor e teste gráfico 58/80 mm incorporados à branch atual. Ponte restrita à origem/rota oficial e comandos de configuração/teste; não aceita envio de pedidos, claim ou mudança de titularidade. Próximo passo: validar contratos VPS de autorização e fila, transferência exclusiva e segunda via independente; não publicar antes dos testes físicos e dos alertas em segundo plano.

Segunda via candidata: botão de pedido aceito abre confirmação manual, reconsulta autorização e pedido no estabelecimento, usa raster marcado SEGUNDA VIA e rota principal local com largura salva. Identificador de solicitação em ledger nativo separado; sem RPC de reimpressão, claim ou transferência. Sem repetição automática em caso de falha ou timeout. Não homologa impressão física, enriquecimento de contato iFood ou identidade gráfica completa. Automação Android continua bloqueada.

Revisão de ergonomia: nome e logotipo autorizado da loja, controles de configuração recolhidos, tema escuro de baixo brilho e quadro compacto. Segunda via reutiliza preferências locais, QR oficial do cardápio e logo quando disponível, sem claim de fila. O telefone/localizador iFood mantido em tabela protegida ainda requer endpoint de leitura autorizada; não acessar a fila Windows para obtê-lo. Testes respeitam largura salva e cancelam renderização ao trocar loja.

Aceite candidato: Android configura somente a mesma política central do Windows, após confirmação de gestor e nova leitura da presença/vínculo do Windows. Nenhum consumidor de aceite adicional. A checagem de vínculo é uma restrição de interface, não uma transferência de titularidade atômica no servidor. Não habilita fila de impressão automática. Validar os RPCs no ambiente VPS e em aparelho físico.

Candidata de proteção no servidor: restaura migração da branch anterior que serializa claim e transferência pela mesma linha de stores; vínculo Android novo somente quando não existe dispositivo vinculado, Windows ativo nem trabalho pendente/incerto. Coluna platform identifica vínculo. Vínculo Windows explícito continua disponível, sem transferência de trabalho em andamento. Consumidor Android isolado/testável revalida autorização antes de preparar/enviar, reconhece ledger terminal e nunca reenvia resultado incerto. Não está montado na UI nem permitido na ponte; aplicar/homologar primeiro no banco de staging e conferir comportamento atual da VPS. Nenhuma alteração em produção.

Segurança adicional candidata: autorização de envio única e persistente no servidor, antes do transporte nativo. Resposta perdida ou ACK perdido não libera segundo envio; resultado incerto requer conferência manual. Teste SQL integrado cobre Windows vinculado/online, permissão por loja e autorização única. A ponte automática continua desabilitada até validação VPS.

Base atualizada para Windows 0.12.55, preservando as duas sobreposições de restauração. Novo teste PostgreSQL concorrente simula dois vínculos Android, duas autorizações de envio, tentativa de transferência durante trabalho salvo e envio incerto. Sem ligação à fila em produção nesta etapa.
