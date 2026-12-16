# Procedência da marca e das ACs Raiz da ICP-Brasil

## Marca

`ICP-Brasil_Vertical_Positiva.png` (2834 × 3432 px, SHA-256
`0ba5754e3a1aab8fc809b6b5b4e9599fb6b7ab2334548a219a965b3967c3a8e9`) é a
assinatura principal da marca, sem alteração. O arquivo veio do pacote
`ICPBrasilpng.zip` (SHA-256
`c7758daec73301724fee1135997f801629cdc14a98eb59dedaf143f92ce98585`), baixado
em 2026-12-15 da página de imprensa do ITI:
<https://www.gov.br/iti/pt-br/canais_atendimento/imprensa/imprensa>.

- **Regras de uso:** Manual de Uso da Marca ICP-Brasil, versão 3.0 (março de
  2022), aprovado pela Resolução CG ICP-Brasil nº 199, de 15 de março de 2022.
  O manual pede três coisas: pelo menos 30 px de largura em meio digital,
  área de respiro da largura da letra "a" e nenhuma alteração de cor,
  proporção ou elementos.
- **Direitos:** a marca é da ICP-Brasil, gerida pelo ITI. O site do ITI
  declara a licença Creative Commons Atribuição-SemDerivações 3.0 para seu
  conteúdo, mas nem o manual nem a resolução tratam da redistribuição do
  arquivo. A presença da marca não representa homologação ou endosso do
  OpenPEP-Rx pelo ITI.
- **Uso:** dado como confirmado pelo mantenedor em 2026-12-16. Contato do ITI para a marca: comunicacao@iti.gov.br.

## Uso no OpenPEP-Rx

O auxiliar local só desenha a marca na assinatura visível quando a cadeia do
certificado signatário chega a uma das raízes abaixo. A conferência verifica as
assinaturas da cadeia, as datas de validade e se os emissores são ACs. Ela não
consulta revogação (LCR/OCSP) nem confere a política do certificado. A marca tem
30 pt de largura no carimbo de 200 pt e nunca fica abaixo de 24 pt (8,5 mm
impressos), acima do limite de redução do manual (8 mm, 30 px).

## ACs intermediárias

`ac-intermediarias.crt` reúne 170 certificados de AC do pacote oficial "Cadeia
Vigente" (`ACcompactado.zip`, SHA-256
`308ffd2dac3ea3d2b8bab06657a594f9e6418285ef07387a54994fcbb0a66d94`), baixado
em 2026-12-15 de
<https://acraiz.icpbrasil.gov.br/credenciadas/CertificadosAC-ICP-Brasil/ACcompactado.zip>,
listado em
<https://www.gov.br/iti/pt-br/assuntos/repositorio/certificados-das-acs-da-icp-brasil-arquivo-unico-compactado>
(atualizado pelo ITI em 08/12/2026). Os certificados entram sem alteração, em
PEM, cada um precedido do nome e da validade. Foram mantidos os que não são
raiz, estavam válidos no download e têm cadeia verificada até uma das raízes
abaixo. Ficaram de fora 18 do pacote: as raízes e as ACs de SSL, assinatura de
código e da família v7.

Servem para completar cadeias que chegam só com o certificado do titular, como
as do VIDaaS Connect, cujo keychain não costuma ter as intermediárias. Como
qualquer certificado recebido, cada uma só é aceita por uma assinatura
verificada até a raiz. ACs credenciadas depois do download não estão no
arquivo; para elas a marca depende da cadeia que vier com o certificado.

## ACs Raiz

Certificados copiados em 2026-12-15 de <https://acraiz.icpbrasil.gov.br/credenciadas/RAIZ/>,
a partir da lista em
<https://www.gov.br/iti/pt-br/assuntos/repositorio/repositorio-ac-raiz>.
Ficam de fora as raízes expiradas ou revogadas (v1 a v3), a v10 (SSL), a v11
(assinatura de código) e a v7, cuja chave usa um algoritmo experimental
(OID 1.3.6.1.4.1.44588.2.1) que o Node.js não verifica.

| Arquivo | AC Raiz | Válida até | SHA-256 do certificado |
| --- | --- | --- | --- |
| `ac-raiz/ICP-Brasilv4.crt` | Autoridade Certificadora Raiz Brasileira v4 | 2035-04-23 | `F0:C1:5A:FD:25:8F:B6:74:E7:A9:6E:1A:50:FF:87:31:49:36:4B:9E:C7:0D:4D:93:C7:A9:F1:EB:60:60:D0:20` |
| `ac-raiz/ICP-Brasilv5.crt` | Autoridade Certificadora Raiz Brasileira v5 | 2029-03-02 | `CA:A5:3F:C6:09:1C:69:51:88:7C:97:6E:37:8F:6E:F8:9A:A6:37:7C:55:D9:7B:64:75:42:2B:71:ED:7E:9B:17` |
| `ac-raiz/ICP-Brasilv6.crt` | Autoridade Certificadora Raiz Brasileira v6 | 2038-12-28 | `3B:DB:9B:50:93:52:F1:D3:D7:1C:2B:F6:4D:9A:38:A4:E6:CE:BD:A2:78:09:D7:7F:7A:C4:76:CB:DE:6E:31:4A` |
| `ac-raiz/ICP-Brasilv12.crt` | Autoridade Certificadora Raiz Brasileira v12 | 2037-10-22 | `D8:47:8E:37:CE:19:C6:90:CF:65:73:81:E6:8F:E6:00:E4:E1:A0:42:53:68:30:F0:68:47:E0:3E:55:4C:4B:01` |
| `ac-raiz/ICP-Brasilv13.crt` | Autoridade Certificadora Raiz Brasileira v13 | 2045-02-14 | `2B:07:D0:BC:02:C4:A6:E0:47:8E:D2:2D:0D:99:E8:F9:7E:18:27:B2:69:09:76:96:A7:FE:B6:AA:D3:0C:3A:C8` |
