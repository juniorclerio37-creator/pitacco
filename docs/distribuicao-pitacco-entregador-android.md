# Distribuição estável do Pitacco Entregador no Android

Aplicativo `br.com.pitacco.entregador`. A compilação de teste utiliza o identificador separado br.com.pitacco.entregador.teste. Somente a versão estável assinada com a chave oficial é oferecida aos entregadores. A conta e as entregas continuam no servidor.

## Configurar o GitHub Actions

Em **Settings → Secrets and variables → Actions**, configure:

| Nome | Tipo | Conteúdo |
| --- | --- | --- |
| `PITACCO_FIREBASE_ANDROID_JSON` | Segredo | Configuração do aplicativo Android obtida no Firebase |
| `PITACCO_ANDROID_KEYSTORE_BASE64` | Segredo | Keystore de distribuição codificado em Base64 |
| `PITACCO_ANDROID_KEYSTORE_PASSWORD` | Segredo | Senha do keystore |
| `PITACCO_ANDROID_KEY_ALIAS` | Segredo | Alias da chave Android |
| `PITACCO_ANDROID_KEY_PASSWORD` | Segredo | Senha da chave |
| `PITACCO_ANDROID_CERT_SHA256` | Variável | Impressão digital SHA-256 do certificado oficial |

Guarde uma cópia segura do keystore e mantenha a mesma chave de distribuição nas próximas versões. Na compilação, o GitHub Actions rejeita a assinatura de outro certificado. A opção **estavel** está disponível em **Actions → Pitacco Entregador APK → Run workflow**, usando a branch `main`.

## Publicar

1. Após aprovação dos testes e integração em main, compile a versão estável. A publicação exige a assinatura oficial e a conferência do hash e da identidade do APK.
2. O workflow cria um GitHub Release estável com APK, assinatura e SHA-256. Não publicar artefatos de teste.
3. O workflow da interface consulta os releases oficiais e grava a versão, data e link no HTML do site entregador.pitacco.com.br. Após publicar, verifica o link retornado pelo site. A consulta dinâmica permanece como redundância.
4. Conferir a versão exibida e instalar em aparelho autorizado para homologação. A publicação Play Console é uma etapa separada. O catálogo do Super Admin pode precisar de sincronização independente; não confundir o site atualizado com atualização de todas as linhas do banco.

O push de novas atribuições também exige [a ativação do envio no Supabase](ativacao-push-entregador-android.md). A assinatura oficial do Windows é independente. O workflow **Pitacco Windows** usa `PITACCO_SIGN_PFX_BASE64` e `PITACCO_SIGN_PFX_PASSWORD`.
