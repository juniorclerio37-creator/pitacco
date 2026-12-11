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
