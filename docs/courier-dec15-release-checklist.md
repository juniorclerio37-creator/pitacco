# Pitacco Entregador — checklist de publicação integrada (#407)

**Não é autorização automática de publicação.** Validar a revisão exata aprovada, sem executar testes sintéticos em produção. Não fazer merge independente dos PRs #400/#402/#404/#406 sobre este pacote.

## 1. Pré-requisitos
- CI completo verde, incluindo PostgreSQL, PGlite, Deno, APK, Google Play, Windows, site e Control Center.
- Backup validado da VPS; comparar definições e dependências do banco com `docs/sql/courier-pickup-production-readonly-check.sql`. Confirmar schema Storage, políticas existentes e API gateway.
- Conferir credenciais exclusivamente no servidor, sem enviá-las ao GitHub, logs ou chat. Validar Edge Runtime com npm:jpeg-js@0.4.4 no ambiente de homologação.
- Confirmar que a origem efetiva de API usada pelo entregador e acompanhamento roteia para as funções publicadas. Verificar bucket privado e proteção contra abuso do proxy público no gateway; limites de corpo, taxa e tempo.
- Conferir o campo de foto permitido na documentação oficial dos marketplaces. Sem contrato comprovado, não enviar foto à 99Food, iFood ou outros canais. Compartilhamento no cardápio é separado.

## 2. Instalação em ambiente de teste
1. SQL candidato de coleta coletiva e devolução individual à fila: `docs/sql/courier-pickup-group-and-queue-return-candidate.sql`. Manter gate específico de devolução à fila 99Food fechado até validar o contrato.
2. SQL contador de pedidos prontos: `docs/sql/courier-ready-own-orders-count-candidate.sql`.
3. SQL foto: `docs/sql/courier-profile-photo-candidate.sql`. Testar isolamento com a API Storage real (o CI usa tabelas de teste).
4. Publicar e verificar Edge Functions `pitacco-courier-access`, `courier-profile-upload`, `courier-tracking-photo` com autenticação conforme configuração do repo. Nunca expor service role.
5. Só então disponibilizar frontend e APK de homologação.

## 3. Homologação operacional
- Em um pedido controlado por vez: cardápio digital, iFood e 99Food próprios. Não abrir testes sintéticos em lojas reais.
- Antes da coleta: indicador soma exclusivamente pedidos prontos próprios; desconta individualmente a cada coleta. Retirada pelo cliente, pedidos nativos, concluídos e cancelados não entram.
- Dois pedidos do mesmo estabelecimento: confirmar chegada, coleta e saída coletiva; devolver um individualmente à fila antes da chegada. Preservar os demais, valores, código e histórico.
- Alternar Wi-Fi/dados, interromper rede, retomar app e verificar sessão persistente; confirmar bloqueio após desativação e troca de senha. Não confundir falha de conexão com senha incorreta.
- Conferir cards com vários pedidos em aparelhos pequenos, textos legíveis, ações e detalhes.
- Foto opcional: adicionar/trocar/remover usando seletor Android; verificar imagem no cliente apenas em entrega própria ativa com token válido; ocultar ao concluir/cancelar, perder autorização, trocar entregador ou expirar token. Testar tentativa de leitura/alteração por outra conta e anonimato, limite do upload e reprocessamento real.
- Não afirmar que a foto é compartilhada com marketplaces até confirmar suporte oficial.

## 4. Produção
Somente após todos os itens anteriores: revisar diff e SHA, aplicar backend primeiro em janela controlada, validar saúde e pedidos em andamento, publicar frontend e APK, então distribuir build aprovado na Play. Preservar a versão anterior e o procedimento de reversão; não reverter esquema de forma destrutiva nem descartar auditoria ou pedidos. Em falha, interromper a expansão e restaurar a versão de frontend/Edge compatível, avaliar DDL com backup e manter dados reais intactos.
