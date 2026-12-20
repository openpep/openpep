<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# OpenPEP-Rx

Módulo independente de prescrição: interface no navegador, SQLite local,
modelos PDF, estoque SNCR e assinatura de PDFs por VIDaaS Connect no Mac ou por
certificado A1 (`.pfx`/`.p12`), que não depende do macOS (testado em Linux).
**Alfa para testes sintéticos, sem liberação clínica.**

## Executar

Requer Node.js 24.20 ou posterior da série 24. Para assinatura com VIDaaS: macOS, Xcode
Command Line Tools e VIDaaS Connect instalado e autenticado.

```sh
npm ci
npm run build:signer   # somente macOS, para VIDaaS
npm run local
```

Abra o endereço de abertura exibido no terminal
(`http://127.0.0.1:4197/abrir?chave=…`). Ele vale uma vez por execução e entrega
ao navegador que o abrir o cookie da sessão local; sem esse cookie ou um
pareamento web, o serviço não entrega o token da sessão. Para usar outro
navegador, reinicie o serviço. O cookie não isola portas em `127.0.0.1`, e quem
lê o terminal ou os cookies do navegador obtém a sessão. No macOS, depois da
instalação, também é possível usar `Abrir-OpenPEP-Rx.command`. Mantenha o
serviço local aberto durante o uso.

Para começar, escolha **Nova receita**, cadastre emitente e paciente sintéticos
e marque **Ensaio sem consumir numeração SNCR**. Revise o PDF antes de qualquer
assinatura. O certificado do VIDaaS está em nuvem e exige conexão.

O banco fica em `.local-data/prescricao/`. Para escolher outra pasta, copie
`.env.example` para `.env` e configure `OPENPEP_DATA_DIR` com um caminho absoluto.
Credenciais e bancos locais não devem entrar no Git. Não use cópias simultâneas
do mesmo estoque: o controle offline não impede duplicação entre clones.

Para assinar com A1, abra a página de assinatura, escolha **Usar certificado
A1**, selecione o arquivo e informe a senha. O arquivo e a senha seguem apenas
para o serviço local; a chave fica em memória por até 10 minutos e serve a uma
assinatura. O ambiente web pareado não pode abrir nem usar o A1. Nesta versão, o
A1 assina PDFs avulsos, não receitas. O PDF recebe assinatura
`ETSI.CAdES.detached` com os atributos assinados e o identificador da política
ICP-Brasil PAdES AD-RB v1.3 (`local/cades.mjs`). O DOC-ICP-15.03 lista
`PBAD_PAdES`/`PBAD.PAdES` no dicionário da assinatura, valores que leitores
comuns não validam; a conformidade não está demonstrada até o validador do ITI
aceitar uma assinatura com certificado real.

No macOS, com o assinador compilado, **Usar certificado do Keychain** lista os
certificados com chave no Keychain (sem token nem Secure Enclave) e mostra só
os que têm cadeia ICP-Brasil conferida pelo serviço local. A chave não sai do
Keychain: o assinador nativo assina como no VIDaaS (`adbe.pkcs7.detached`) e o
macOS pede permissão para usar a chave. Só a página local consulta o Keychain;
o ambiente web pareado não lista nem assina com esses certificados.

A marca ICP-Brasil entra na assinatura visível, com pelo menos 24 pt de largura,
quando a cadeia do certificado chega a uma AC Raiz da ICP-Brasil guardada em
`assets/icp-brasil/ac-raiz`. A cadeia vem do arquivo A1 ou do macOS, no caso
do VIDaaS, e é completada sem rede com as ACs intermediárias do pacote oficial
do ITI em `assets/icp-brasil/ac-intermediarias.crt`. A
conferência verifica assinaturas, datas e emissores. Ela não consulta revogação
nem a política do certificado, e por isso não equivale à validação ICP-Brasil.

O portal SNCR por provedor é opcional e separado: recebe a identificação do
estoque, autentica o prescritor e entrega um lote para importação local. O portal
de documentos só recebe PDFs após confirmação individual. Instalar o módulo
não provisiona esses serviços. O portal SNCR identifica a conta pelo cabeçalho
`oai-authenticated-user-id`, que a hospedagem precisa definir e não pode aceitar
do cliente, e permite no máximo 10 logins SNCR por conta a cada hora. O ambiente web pareado não grava números diretamente: o pedido passa pelo portal, e o resultado só entra no estoque local como lote assinado, conferido pelo auxiliar com a chave pública configurada. Seus
geradores estão em `scripts/preparar-portal.mjs` e
`scripts/preparar-documentos.mjs`, com configuração em `.env.example`.

## Aplicativo para Mac

**Baixar:** [OpenPEP Assinador 0.1.0 para Mac](https://github.com/openpep/openpep/releases/tag/assinador-mac-v0.1.0)
(ZIP notarizado pela Apple, com o SHA-256 e as instruções de instalação).

`npm run build:mac` gera `mac/build/OpenPEP Assinador.app`, um assinador de
PDF avulso para macOS 15.2 ou posterior, sem terminal nem navegador. O binário
é universal (arm64 e x86_64); os testes do app rodam só na arquitetura da
máquina que compila. Não faz receitas.

O fluxo é: soltar o PDF na janela (ou abrir pelo Finder), clicar em Assinar,
clicar na página onde a assinatura deve ficar (ou escolher “Assinar sem marca
visual”) e confirmar. A confirmação é a autorização: só depois dela o macOS
pede a senha do certificado do Keychain ou o VIDaaS Connect pede a aprovação.
Em seguida o app oferece salvar o PDF assinado onde o usuário escolher.
Ao abrir, a primeira página aparece inteira; a barra inferior tem paginação
(⌥↑ e ⌥↓), zoom (⌘−, ⌘+) e página inteira (⌘0), e arrastar o documento o move.

Na primeira vez, Assinar abre a lista dos certificados ICP-Brasil com chave
neste Mac, numa lista só: os do Keychain e os do VIDaaS Connect, consultados
separadamente, o Keychain primeiro, para que um token sem resposta não segure
os certificados do Keychain. A opção “Usar
como padrão” vem marcada; depois que a assinatura dá certo, o app guarda nas
preferências do Mac (UserDefaults) a impressão digital SHA-256 do certificado,
a origem e o nome do titular sem CPF, nunca a chave, a senha ou o PDF. Ao abrir
um PDF, consulta só essa origem e seleciona o padrão; se ele não aparecer, não
seleciona outro e explica o que fazer. Os Ajustes (⌘,) mostram o padrão,
permitem esquecê-lo e definem o tamanho da assinatura (pequeno por padrão). O
app avisa quando o certificado vence em até 30 dias.

A preparação do PDF é a mesma de `local/prepare-pdf.mjs`, executada num WebKit
oculto, sem página carregada e com armazenamento não persistente. A assinatura
usa `local/LocalPDFSigner.swift`, o mesmo núcleo do assinador do VIDaaS. A
conferência ICP-Brasil (`mac/ICPBrasil.swift`) percorre a cadeia como
`local/icp-brasil.mjs`; ela não verifica Ed448, usado no ICP-Brasil só pelas
ACs de objetos metrológicos. Ao fim da compilação, `tests/mac-app.test.js`
compara o app com o Node: bytes da preparação, decisão ICP-Brasil com cadeias
sintéticas e com cada AC intermediária embutida, e a posição da assinatura
após um clique. Também confere a escolha do certificado padrão, com as
preferências gravadas num domínio descartável, e que a primeira página cabe
inteira na janela ao abrir. A compilação local usa assinatura ad hoc.

`npm run build:mac -- --notarize <perfil>` usa o perfil do `notarytool`
guardado no Keychain e o único certificado "Developer ID Application" do
Keychain (ou `OPENPEP_MAC_SIGN_IDENTITY`). Assina com hardened runtime, roda os
mesmos testes, envia à Apple e só aceita o status `Accepted`. Grampeia o
comprovante, confere com `stapler validate`, `codesign --verify --strict` e
`spctl`, e grava `mac/build/OpenPEP-Assinador-<versão>.zip`. A identidade e o
perfil ficam fora do repositório. O ícone é desenhado no build a partir da
marca do OpenPEP (`scripts/mac-icon.swift`).

`npm run release:mac` faz o mesmo com o perfil `openpep-notary` (ou
`OPENPEP_NOTARY_PROFILE`) e grava ao lado do ZIP o `.sha256` e as notas da
versão. O script só imprime o comando `gh release create`; publicar o release
`assinador-mac-v<versão>` é uma decisão de quem mantém o projeto, assim como
atualizar o link acima e o do site para a versão nova.

## Verificar

`npm test` executa os testes sintéticos; `npm run release` gera o ZIP de
código-fonte. Compilar ou testar não solicita numeração de produção nem libera
uso clínico. A integridade CMS verificada não comprova conformidade ICP-Brasil,
revogação ou perfil PAdES.

Código sob AGPL-3.0-or-later. Preserve [NOTICE](NOTICE), [licenças](LICENSING.md)
e [procedência dos catálogos](data/PROVENANCE.md). Os materiais da Anvisa
seguem os termos descritos em [licenças](LICENSING.md).
