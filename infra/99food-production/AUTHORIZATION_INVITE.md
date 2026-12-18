# Convites oficiais 99Food — prova de integração

Referência: [Portal do Desenvolvedor 99Food](https://developer-food.99app.com/pt-BR/openapi),
Food → Authorization Module → Get Authorization Web Page.

A operação documentada é `POST /v1/auth/authorizationpage/getUrl`, com
`app_id` (long), retorno `data.url` e validade de sete dias. Os campos
comuns de assinatura `timestamp` e `sign` seguem a convenção de assinatura
da API usada pelo cliente de produção; a aceitação real por esta operação
ainda precisa ser confirmada. Não se calcula nem se modifica a assinatura
do URL retornado pelo provedor.

## Ensaio

```sh
cd infra/99food-production
python3 -B -m unittest -v test_authorization_invite
```

Na VPS, como root, execute uma cópia revisada de
`authorization_invite.py --check`. O script lê o App Secret do cofre
systemd-creds existente, faz exatamente uma chamada, valida o retorno e
informa apenas o resultado e a validade. Não há mudança no banco, nos
serviços, no token operacional ou na autorização de lojas.

`--show-link` é uma alternativa explícita para terminal interativo privado,
após a confirmação do ensaio; não cole o URL em logs, tickets ou chats.
O lojista precisa selecionar a loja correta e autorizar no portal.
A liberação operacional continua condicionada à verificação oficial
da identidade, do token individual e do escopo do estabelecimento.

## Arquitetura inicialmente condicionada à prova real

Conectar a aprovação do Control Center a uma fila privada de convites
por solicitação. Um trabalhador de VPS lê o cofre, gera o URL oficial,
persiste o convite apenas para a solicitação selecionada e libera o botão
do lojista. Controlar expiração, tentativa concorrente, revisão/rejeição
e separação de lojas; jamais interpretar a emissão do convite como
autorização ou ativação. Preservar a opção manual. Esta etapa não foi
implantada pelo ensaio inicial.

## Resultado do ensaio e integração

Em 17/12/2026 o operador confirmou `99FOOD_CONVITE_GERADO_OK` com a credencial
de produção, sem divulgar a URL. O fluxo automático agora utiliza a fila
privada criada por `infra/multilojas/owner_99food_requests.sql`, e
`authorization_invite_worker.py` mais os arquivos systemd deste diretório.
A instalação é separada do runtime de pedidos. O timer só trabalha em
solicitações explicitamente aprovadas pelo proprietário. O worker faz uma
tentativa; falhas ou claims abandonados pedem nova ação do proprietário.
A opção manual permanece disponível e invalida uma geração anterior.
A expiração da URL automática oculta o botão e permite emitir outro convite.
A etapa de cadastro das credenciais individuais e verificação oficial da loja
permanece intacta.

Para implantação, aplique o SQL revisado na VPS, instale os dois módulos Python
em /opt/pitacco-99food-production/invites (root, 0700; arquivos 0600), e instale
o service/timer sob /etc/systemd/system. Ative somente o timer de convites
após conferir o estado e os testes do PR; não reinicie serviços existentes.
O worker exige acesso local ao contêiner supabase-db e ao cofre.
