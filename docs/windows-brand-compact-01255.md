# Windows 0.12.55 — ergonomia e identidade

- Somente o símbolo existente da sacola branca no pin vermelho, derivado dos caminhos vetoriais oficiais, na barra nativa e atalhos/instalador. A identidade dentro do painel continua sendo a do estabelecimento.
- Tema claro: laranja queimado fosco. Tema escuro: grafite quente com seleção e detalhes laranja. Contraste textual preservado. Sem degradê intenso.
- Cabeçalho compacto e indicadores: conexão (presença Windows), funcionamento (horários/pausa do cardápio), impressão (configuração e falhas locais, não prova física), alertas (última resposta válida do monitor nativo). Sem estados verdes inventados.
- Sem mudanças no fluxo de pedidos, impressão, aceite ou áudio. Verificar no Windows real, em ambos os temas, antes de publicar. Atalhos antigos podem manter cache do ícone.

- O indicador da impressão recebe somente um resumo da consulta local já autenticada; não abre nova consulta à fila nem altera sua ativação. Resumo expira após 8 segundos e não pode atravessar troca de loja. Teste Chromium mantém a exigência de zero leituras prematuras e confere os dois temas.
