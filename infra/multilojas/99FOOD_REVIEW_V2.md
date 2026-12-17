# Solicitações 99Food — produção

A fila de solicitações no Control Center é independente de credenciais de
homologação. O prazo informado ao lojista é para análise pelo Pitacco (24 h),
não para a conclusão da autorização pelo provedor.

1. Instalar `owner_99food_requests.sql` com psql no banco Pitacco antes da
   publicação dos dois painéis. A operação é transacional e repetível.
2. No Control Center, abrir Integrações → 99Food → Solicitações. Conferir o
   Shop ID e a titularidade. No Portal do Desenvolvedor da 99Food, selecionar
   o aplicativo Pitacco **de produção** e gerar o convite oficial de autorização
   do estabelecimento. Copiar o convite (HTTPS em subdomínio de 99app.com).
3. Colar o convite na solicitação, aprovar a análise e liberar o link. O lojista
   verá o botão de autorização ao atualizar a tela (consulta a cada 15 s).
   O convite não é exibido em outras lojas. Não coloque App Secret ou token
   nesse campo. Uma recusa oculta o convite e mantém a vaga reservada para
   eventual nova análise.
4. Depois que o lojista autorizar, concluir o vínculo no Portal do Desenvolvedor
   e obter o App Shop ID correto. Preparar a conta pelo coordenador privado
   já instalado no host, usando o UUID exato da solicitação:

   ```sh
   sudo /usr/bin/python3 -B /opt/pitacco-99food-production/multishop/multishop_auto_activation.py enroll UUID_DA_SOLICITACAO
   ```

   Informar App ID, App Shop ID, marca e App Secret no terminal privado.
   Não colar o App Secret no painel, GitHub, histórico ou suporte.
   A preparação confere a identidade na API e cifra o segredo no cofre.
   O timer existente verifica a autorização e ativa apenas a conta comprovada.
5. O status de revisão não ativa pedidos, ações, impressão ou logística. O
   estado `authorized` sozinho é mostrado como autorização registrada, não
   como conexão operacional; a confirmação multiloja exige evidência de
   ativação verificada e escopo habilitado. A conta legada permanece intacta.

O link exato é fornecido pelo portal oficial, não gerado pelo Pitacco. Não há
ponte de segredos entre navegador e host nesta entrega. Não alterar diretamente
as flags operacionais para simular aprovação.

Testes: `node --test tests/marketplace-99food-review.test.mjs` e
`node tests/marketplace-99food-review.postgres.mjs` (DATABASE_URL de PostgreSQL
isolado com permissão para criar/remover banco, nunca usar produção).
