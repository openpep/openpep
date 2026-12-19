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

`npm run build:mac` gera `mac/build/OpenPEP Assinador.app`, um assinador de
PDF avulso para macOS 15.2 ou posterior, sem terminal nem navegador. O binário
é universal (arm64 e x86_64); os testes do app rodam só na arquitetura da
máquina que compila. O app começa por uma área para soltar o PDF (também abre pelo Finder),
lista certificados do VIDaaS Connect ou do Keychain, posiciona a assinatura com
um clique e oferece salvar o PDF assinado onde o usuário escolher. Não faz
receitas.

A preparação do PDF é a mesma de `local/prepare-pdf.mjs`, executada num WebKit
oculto, sem página carregada e com armazenamento não persistente. A assinatura
usa `local/LocalPDFSigner.swift`, o mesmo núcleo do assinador do VIDaaS. A
conferência ICP-Brasil (`mac/ICPBrasil.swift`) percorre a cadeia como
`local/icp-brasil.mjs`; ela não verifica Ed448, usado no ICP-Brasil só pelas
ACs de objetos metrológicos. Ao fim da compilação, `tests/mac-app.test.js`
compara o app com o Node: bytes da preparação, decisão ICP-Brasil com cadeias
sintéticas e com cada AC intermediária embutida, e a posição da assinatura
após um clique. A compilação local usa assinatura ad hoc.

`npm run build:mac -- --notarize <perfil>` usa o perfil do `notarytool`
guardado no Keychain e o único certificado "Developer ID Application" do
Keychain (ou `OPENPEP_MAC_SIGN_IDENTITY`). Assina com hardened runtime, roda os
mesmos testes, envia à Apple e só aceita o status `Accepted`. Grampeia o
comprovante, confere com `stapler validate`, `codesign --verify --strict` e
`spctl`, e grava `mac/build/OpenPEP-Assinador-<versão>.zip`. A identidade e o
perfil ficam fora do repositório.

## OpenPEP-Rx para Mac

`npm run build:mac-rx` gera `mac-rx/build/OpenPEP-Rx.app`, o OpenPEP-Rx
completo numa janela própria, para macOS 15.2 ou posterior em Apple Silicon:
receitas, numeração SNCR, dados locais e assinatura de PDF, sem terminal nem
navegador. O app inicia o mesmo `local/server.mjs` com o Node.js oficial
embutido (versão e SHA-256 fixados em `scripts/build-mac-rx.mjs`; o build baixa
o arquivo de nodejs.org uma vez e o recusa se o hash não conferir) e mostra as
páginas num WKWebView sem dados persistentes.

O banco fica em `~/Library/Application Support/OpenPEP-Rx`. O app começa com
uma pasta vazia e não copia o estoque do terminal: cópias do mesmo estoque podem
duplicar números. O serviço usa a porta 4197, a mesma do endereço de retorno do
SNCR; com o OpenPEP-Rx do terminal aberto, o app avisa e não inicia. O serviço
recebe um ambiente limpo, sem `.env`: pareamento web, SNCR por variável e portal
de documentos ficam desligados até serem configurados nas páginas do app.
Encerrar o app encerra o serviço. Páginas de outros sites abrem no navegador
padrão, exceto o login do SNCR, que precisa voltar ao serviço local na mesma
janela.

Ao fim da compilação, `tests/mac-rx-app.test.js` inicia o serviço como o app,
confere o endereço de abertura de uso único, o ambiente limpo e o encerramento
junto com o app. A compilação local usa assinatura ad hoc; o app ainda não é
notarizado.

## Verificar

`npm test` executa os testes sintéticos; `npm run release` gera o ZIP de
código-fonte. Compilar ou testar não solicita numeração de produção nem libera
uso clínico. A integridade CMS verificada não comprova conformidade ICP-Brasil,
revogação ou perfil PAdES.

Código sob AGPL-3.0-or-later. Preserve [NOTICE](NOTICE), [licenças](LICENSING.md)
e [procedência dos catálogos](data/PROVENANCE.md). Os materiais da Anvisa
seguem os termos descritos em [licenças](LICENSING.md).
