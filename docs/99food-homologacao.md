# Homologação 99Food no Pitacco

Use uma loja de teste cadastrada no portal da 99Food e vinculada à loja de homologação no Pitacco. Mantenha a rota de produção bloqueada durante todo o roteiro. Confirme a lista oficial de cenários e os estados permitidos no portal antes de enviar as evidências à 99Food.

## Revisão da VPS

Localize o receptor `integration-99food-sandbox-webhook`, o administrador `integration-99food-sandbox-admin`, a configuração de renovação e as migrations aplicadas. Compare as fontes e o roteamento com o PR #335. Versione código e modelos de configuração higienizados. Exclua arquivos de ambiente, material criptográfico, credenciais, dumps e logs com dados de clientes.

Antes de habilitar recebimento, confirme que o receptor verifica a chave interna e a assinatura do fornecedor sobre a representação exigida no contrato oficial. Confirme que a chave interna e as credenciais de sandbox têm uso exclusivo nesse ambiente. O HTTP 200 do GET confirma a resposta da rota pública. O POST só deve retornar `errno: 0` após aceitação durável do evento autenticado.

## Cenários e evidências

| Etapa no Control Center | Exercício no sandbox | Resultado esperado |
| --- | --- | --- |
| Acesso ao sandbox | Verificar prontidão, enviar um evento autêntico da 99Food e executar testes locais com assinatura ausente, inválida e corpo alterado | A assinatura oficial é aceita. As negativas falham antes de gravar ou alterar pedidos. O POST de produção permanece bloqueado. |
| Vínculo pelo lojista | Vincular a loja de homologação, testar a mesma operação com outra loja e com identificador de loja desconhecido | Somente a loja vinculada pode receber e operar seus pedidos. |
| Recebimento de pedidos | Gerar pedido pelo sandbox e repetir a entrega do evento | O Pitacco grava um único pedido na loja vinculada, com itens, valores e número público conferidos. O reenvio preserva o pedido original. |
| Aceite, preparo e cancelamento | Usar pedidos distintos para conclusão e cancelamento. Conferir aceite, preparo e estados finais pelos dois sistemas, conforme as transições oficiais. Repetir eventos e simular evento atrasado e resposta ambígua do provedor. | Ambos convergem para o estado esperado. Eventos fora de ordem não regridem o pedido. As tentativas de sincronização respeitam a idempotência e a política de reenvio. |
| Entrega da loja | Gerar pedido de entrega própria e seguir o fluxo de atribuição e conclusão | A atribuição de motoboy fica disponível e os estados previstos são sincronizados. |
| Entrega pela 99Food | Gerar pedido com logística da plataforma | O Pitacco reflete os estados da logística 99Food e bloqueia atribuição de motoboy da loja. |
| Verificação operacional | Executar a renovação já existente pelo agendador de sandbox. Exercitar execução concorrente, falha transitória e recuperação em ambiente isolado. | A renovação ocorre antes do vencimento, preserva a última credencial utilizável em falha e atualiza o cofre de forma consistente. |

Registre para cada execução a loja de homologação, o horário, o caso exercitado, o resultado nos dois sistemas e a revisão implantada. Use referências de teste higienizadas. Registre os resultados por loja no painel **Homologação 99Food**, que documenta a aprovação em teste.

## Liberação no Control Center

Após a aprovação formal da 99Food, confira as permissões concedidas e registre a referência à aprovação. Revise os controles efetivos de produção para ambiente, loja, autenticação do webhook e operação administrativa antes de liberar uma única loja autorizada. Valide que o desligamento específico da 99Food impede novas ingestões e sincronizações para essa loja. A liberação permanece pendente enquanto faltarem a aprovação oficial ou as evidências dos controles.


## Registro do endpoint de confirmação do entregador (VPS e Tunnel)

O PR #346 implementa o PIN oficial no piloto sandbox. O arquivo `supabase/config.toml` não é a lista de despacho do Edge Runtime autogerenciado: o handler valida o usuário via Auth e a entrega via RPC, independentemente da configuração do CLI.

Em 11/12/2026 o piloto apresentou HTTP 404 em duas camadas. A correção operacional foi registrar exclusivamente `"pitacco-99food-courier-code": true` no mapa `PITACCO_AUTH` da VPS (JWT obrigatório) e acrescentar ao Cloudflare Tunnel a regra específica abaixo, antes do fallback HTTP 404. Não substituir o mapa por uma lista parcial nem liberar todos os endpoints.

| Host | Expressão de caminho | Origem |
| --- | --- | --- |
| api.pitacco.com.br | `^/functions/v1/pitacco-99food-courier-code$` | `http://127.0.0.1:8000` |

O túnel passou da versão 16 para 17, com todas as regras anteriores preservadas. A checagem de 11/12 retornou HTTP 204 público para esta função e para Mercado Pago OAuth, e HTTP 404 para uma função inexistente. Isso comprova roteamento e preflight, não aprovação do PIN nem ativação do piloto.

Antes e após cada publicação da VPS, execute `python3 scripts/ensure-99food-courier-gateway.py` no checkout revisado. O comando padrão é somente leitura. Se a entrada estiver ausente, `--apply` cria backup e acrescenta apenas a entrada JWT; não reinicia o runtime. Em janela de manutenção, após revisão, reinicie apenas o Edge Runtime e valide os endpoints localmente e publicamente. Se houver regressão, restaure o backup e reinicie o runtime em janela controlada. Verifique também a regra exata do Tunnel, sem ampliar o fallback. Não altere as demais rotas nem a política de autenticação do piloto.

Validação funcional, somente com pedido novo de homologação e entregador autorizado: confirmar que a consulta `operation: status` identifica a entrega como elegível sem enviar PIN ao provedor; testar a rejeição de acesso sem sessão e de outro entregador; executar o cenário oficial de código incorreto, respeitando o limite de tentativas; usar o PIN correto somente após autorização do operador; confirmar conclusão no provedor, no pedido e na corrida do entregador. Em resposta ambígua, consultar prova de conclusão sem reenviar o PIN automaticamente. Não registrar PIN, JWT, credenciais ou dados pessoais nas evidências. A existência da rota não autoriza habilitar o piloto para outras lojas nem produção comercial.
