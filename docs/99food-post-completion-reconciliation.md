# 99Food: conciliação após conclusão

Decisão do lojista em 14/12/2026: conciliar financeiramente após a conclusão do pedido, não antes do preparo.

## Contratos separados

1. Admissão: autenticar evento, loja, identidade, itens, logística e estado oficial. Admitir o pedido legítimo sem depender da classificação de promoção, mantendo valores desconhecidos nulos. Não converter uma falha de integridade em admissão.
2. Pagamento operacional: antes de liberar cobrança ou saída com pagamento na entrega, verificar apenas método, responsável pela cobrança, valor exato, troco e evidência oficial. Entrega pela 99Food não gera cobrança do entregador próprio. Não marcar pagamento online como recebido pelo entregador. A proteção de pagamento desconhecido permanece ativa até existir uma transição própria, comprovada e testada.
3. Conclusão: sincronizar estado oficial 600; manter PIN obrigatório quando aplicável. Não depender de conciliação de comissão, descontos, repasse ou subsídio para concluir. Uma confirmação externa não deve fabricar PIN ou recebimento local.
4. Conciliação definitiva: somente após conclusão oficial e local, em fila persistente independente, com backoff. Reconciliar bases e valores finais com duas leituras oficiais consistentes e o evento original autenticado. Mudanças legítimas por estorno exigem contrato específico. Não reabrir entregas, alterar estado do pedido, repetir impressão ou notificação, nem inferir repasse líquido de valores do consumidor.
5. Cancelamentos: fluxo terminal separado de conciliação/estorno, sem lançar venda concluída.

## Segurança de publicação

A função de promoção e a fila anteriores para status 100/200 são experimentos pré-conclusão, não autorizados para instalação/ativação no fluxo definitivo. A fila final deve exigir status oficial 600 e preparação local completed, não aceitar status intermediário. A transição de pagamento operacional precisa de autorização própria (não de um atalho que marque toda a parte financeira verificada). A proteção de comissão continua vigente enquanto não houver conciliação final.

A admissão direta permanece desabilitada até os testes de pagamento, conclusão, consumidores financeiros e conciliação terminal passarem. A integração legada e a recuperação histórica já instalada não são alteradas por esta decisão.
