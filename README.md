<!-- SPDX-License-Identifier: CC-BY-4.0 -->

# OpenPEP

<p align="center">
  <img src="assets/brand/openpep-logo.png" width="180" alt="Bem-te-vi, símbolo do OpenPEP">
</p>

**Boas tecnologias desaparecem na paisagem.**

Um prontuário ambulatorial brasileiro de código aberto, com transcrição, inteligência artificial e registros em arquivos locais. Feito para que o profissional conduza a consulta, revise o que a IA propõe e mantenha o controle do prontuário.

[Conheça o OpenPEP e assista ao filme](https://openpep.com.br)

![Consulta de demonstração no OpenPEP](website/assets/screenshots/ana-consulta.webp)

**Alfa experimental `0.1.0-alpha.1`, sem liberação para uso clínico.** Use somente dados sintéticos. O OpenPEP ainda não tem instalador público; por enquanto, compile-o (veja [Experimente](#experimente)).

## Neste repositório

| Projeto | O que é | Onde |
|---|---|---|
| **OpenPEP** | O prontuário: aplicativo nativo para Mac, em SwiftUI | [`apps/macos`](apps/macos) |
| **OpenPEP-Rx** | Módulo independente de prescrição: interface no navegador, serviço local, SQLite e numeração SNCR. Não substitui o aplicativo nativo | [`apps/openpep-rx`](apps/openpep-rx/README.md) |
| **OpenPEP Rx para Mac** | Em desenvolvimento: aplicativo nativo só para receitas e documentos, com cofre local de números do SNCR. Começa em ensaio | [`apps/macos/OpenPEPRx`](apps/macos/OpenPEPRx), com o núcleo em [`apps/macos/Packages/OpenPEPDocumentos`](apps/macos/Packages/OpenPEPDocumentos) |
| **OpenPEP Assinador** | Aplicativo para Mac que assina qualquer PDF com certificado ICP-Brasil (A1 do Acesso às Chaves ou VIDaaS). [Baixe a versão 0.1.0](https://github.com/openpep/openpep/releases/tag/assinador-mac-v0.1.0), notarizada pela Apple | [`apps/openpep-rx/mac`](apps/openpep-rx/README.md#openpep-assinador-para-mac), com o núcleo de assinatura do OpenPEP-Rx |
| **Schemas e `vaultctl`** | Validam a estrutura da pasta do prontuário, independentemente do aplicativo | [`packages/protocol-schema`](packages/protocol-schema), [`tools/vaultctl`](tools/vaultctl) |
| **Site** | openpep.com.br, incluindo a página do OpenPEP-Rx e a de [pedido de números do SNCR](website/sncr) | [`website`](website) |

## O que já está no aplicativo

- **Voz e IA na consulta:** transcrição local ou pela OpenAI, resumo revisável e assistente contextual. Serviços externos são opcionais e exigem autorização; recursos locais dependem da disponibilidade no Mac.
- **Prontuário legível:** notas em Markdown, metadados YAML, anexos locais e visão IPS com fontes e revisão profissional. PDFs, imagens e textos podem ser importados para o paciente. A wiki de cada paciente aparece na tela como **Resumo completo**, um assunto por página com as fontes citadas, e as páginas de conceitos como **Outros pacientes com…** e **Por condição**.
- **Agenda e Google Meet:** agenda local e criação de salas do Meet após conectar uma conta Google. Na alfa, a conexão requer importar um JSON OAuth de aplicativo Desktop; as instruções estão nas configurações. A chamada abre no navegador.
- **Receitas e documentos:** composição e geração local de PDFs, integração com o SNCR para numeração e assinatura com VIDaaS Connect ou certificado A1 do Keychain, com carimbo visível opcional nos documentos. O certificado é pedido na primeira assinatura de cada sessão, ou fica definido como preferido em Ajustes, e pode ser trocado na hora de assinar. Um PDF de fora do prontuário pode ser assinado e importado para o paciente. O Assinador, na barra lateral, assina qualquer PDF sem ligá-lo a um paciente e só o salva onde o médico escolher. Homologação é o padrão do SNCR; produção exige escolha explícita e autorização própria.
- **Controle dos registros:** rascunhos com salvamento automático, finalização com autenticação do Mac, correção da nota final por adendo e da wiki e do IPS por nota complementar, exportação, backup e restauração em uma nova pasta.

## O prontuário é uma pasta

Esta é a escolha mais disruptiva do OpenPEP. Os registros clínicos são arquivos abertos numa pasta escolhida pelo profissional, sem banco de dados nem servidor obrigatórios:

```text
prontuario/
  vault.yaml                          identidade e versão do prontuário
  appointments/AAAA/MM/*.yaml         agenda
  recordings/                         áudios das consultas
  wiki/conceitos/<tipo>/*.md          conceitos com os pacientes que os têm na wiki, calculados pelo app
  wiki/log.md                         registro de cada reconstrução dos conceitos
  patients/pt_<id>/
    patient.yaml                      cadastro
    content/encounters/*.md           consultas
    content/notes/{drafts,final,addenda,complementary}/*.md   notas em Markdown com cabeçalho YAML
    raw/AAAA/MM/asset_<id>.*          PDFs, imagens e textos, com ficha .meta.md (SHA-256 e origem)
    wiki/index.md, summary.md         índice e narrativa da wiki, escritos pela IA a partir das fontes
    wiki/<pasta>/*.md                 uma página por problema, medicamento, alergia ou resultado
    wiki/log.md, review.json          registro de cada geração (pelo app) e revisões humanas do IPS
    ips/versions/vNNNN.json           IPS publicado, um Bundle FHIR por versão
    ips/validations.ndjson            quem validou cada item, com o SHA-256 da origem
    .openpep/audit.ndjson             SHA-256 de cada nota final, adendo e nota complementar
```

As notas, os adendos, as notas complementares, os documentos importados e as revisões humanas são a fonte. Índices e as páginas da wiki são derivados e podem ser reconstruídos a partir dela. O IPS é um documento à parte: cada publicação validada pelo profissional vira uma nova versão guardada, e as anteriores são preservadas. A nota final não é editada: correções entram como adendo. Erros da wiki e do IPS são corrigidos por nota complementar, registrada no audit log, que a IA segue em cada reconstrução.

Por isso, **qualquer agente de IA com acesso à pasta lê o prontuário diretamente**, como lê qualquer projeto de código. Não precisa de API, integração ou acesso a um banco de dados. Isso facilita resumir, buscar, migrar e auditar, e abre caminho para que a IA prepare documentos na consulta. Também muda o modelo de segurança. Hoje:

- quem lê a pasta lê tudo; o controle de acesso é o do sistema operacional, sem papéis nem acesso por paciente;
- o OpenPEP não cifra os arquivos; a proteção em repouso depende do FileVault;
- o que um agente lê pode ser enviado ao provedor de IA dele, e leituras feitas fora do aplicativo não ficam registradas;
- o registro de auditoria detecta alteração acidental, mas não adulteração deliberada.

Esses pontos precisam de discussão ampla, técnica, ética, regulatória e profissional, antes de um prontuário assim ser usado na prática diária. A [página de arquitetura e roadmap](https://openpep.com.br/arquitetura.html) ([fonte](website/arquitetura.html)) detalha o modelo de arquivos, o IPS, o papel da IA na consulta e o que vem a seguir.

## Experimente

O alvo inicial é **Mac com Apple Silicon e macOS 26 ou posterior**; a validação recente ocorreu no macOS 27. Windows, sincronização entre dispositivos e recepção web não fazem parte desta alfa.

Use Xcode 27, Swift 6.4, a versão de Node definida em `.node-version` e REUSE:

```sh
brew bundle
make bootstrap
make mac-bootstrap
make check
make mac-check
```

Abra `apps/macos/OpenPEP.xcodeproj` no Xcode, selecione **OpenPEP → My Mac** (ou **OpenPEPRxApp**, para o OpenPEP Rx) e execute com `⌘R`. Configure a assinatura de desenvolvimento localmente, sem versionar credenciais. `make mac-check` compila e testa sem assinatura de código. O cofre de números do OpenPEP Rx usa o Keychain e só abre em um app assinado; `node apps/macos/scripts/release-rx.mjs` monta e verifica o release.

No aplicativo, escolha **Explorar demonstração** ou crie um prontuário em uma pasta vazia. A configuração rápida orienta a chave OpenAI, o teste da conexão e a permissão do microfone; também é possível continuar só com recursos locais. Novos áudios ficam em `recordings/`, dentro do prontuário.

Os schemas TypeScript e o `vaultctl` ainda não verificam o registro de auditoria gravado pelo aplicativo. Os modelos PDF são renderizados localmente em WebKit.

Para o site, execute `npm ci --prefix website` e `npm run build --prefix website` para compilar o Tailwind. As páginas são estáticas; sirva `website/` por HTTP. A publicação no Vercel segue `website/vercel.json`.

## Limites

A IA produz propostas que exigem revisão. O registro de auditoria guarda o hash de cada nota final ao lado dela, sem encadeamento nem assinatura. Ele detecta alterações acidentais, mas quem pode escrever na pasta consegue alterar a nota e o registro juntos sem que o aplicativo perceba. Proteção contra adulteração deliberada ainda não existe. A assinatura atual verifica integridade CMS e confere, sem rede, se a cadeia do certificado chega a uma AC Raiz ICP-Brasil embutida, mas não valida conformidade PAdES, política de assinatura ou revogação. O catálogo CID-10 DATASUS V2008 é histórico e segue os termos descritos em [LICENSING.md](LICENSING.md#catálogo-cid-10-de-terceiros).

Notarização Apple não representa validação clínica. Veja o [aviso de saúde](DISCLAIMER-SAUDE.md).

## Colabore

O projeto está aberto a contribuições de diferentes especialidades e profissões da saúde. Ajude a testar com dados sintéticos, melhorar os fluxos ou adaptar o código. Para contribuir, siga [CONTRIBUTING.md](CONTRIBUTING.md); para falhas de segurança, consulte [SECURITY.md](SECURITY.md).

Aplicativo e site sob **AGPL-3.0-or-later**; schemas e ferramentas sob **Apache-2.0**. Catálogos, marca e mídia têm termos próprios em [LICENSING.md](LICENSING.md). Essas licenças não dão ao projeto direitos sobre os prontuários de quem usa o software.
