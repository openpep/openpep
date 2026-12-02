<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# Licenças e procedência da mídia

- Capturas em `assets/screenshots/`: demonstração com dados sintéticos, Carlos
  Pedrotti e colaboradores, CC BY 4.0.
  `ana-assistente.webp` é o painel do assistente recortado da captura usada no
  filme de 85 s; as respostas nele são texto de demonstração escrito para o
  filme, não saída de um modelo.
- `consulta.webp`: imagem gerada para a apresentação.
- `consultorio-v3.webp`: consultório do herói e da seção final. Edição Gemini 3
  Pro Image (via OpenRouter, 30/11/2026) da imagem anterior, `consultorio-v2.webp`,
  para corrigir a escala da maca; sem pessoas, texto ou marcas. Prompt e original
  em `media/openpep-site-consultorio-v3` do openpep-archive. A versão anterior
  fica no histórico do repositório.
- `bemtevi-flight.webp`: animação extraída do voo do teaser, com transparência.
- `bemtevi/`: bem-te-vi pousado (`pousado`, `olha-cima`, `olha-baixo`,
  `olha-voce`, `agitado`), o galho e a pena. Gemini 3 Pro Image via OpenRouter,
  01/12/2026: a pose base usa como referência um quadro de `bemtevi-flight.webp`
  e as demais, inclusive o galho sem o pássaro, são edições dela no mesmo
  enquadramento; a pena saiu de um prompt próprio. Fundo de cor sólida recortado para transparência. Prompts,
  originais e o script de recorte estão em `media/openpep-site-bemtevi` do
  openpep-archive.
- `film-poster.jpg`: pôster do filme anterior, de 69 s, mantido como imagem de
  compartilhamento. Cenas Google Veo 3.1.
- `openpep-85s.mp4` e `film-poster-85s.jpg`: filme "O prontuário é uma pasta",
  montado no HyperFrames (projeto `media/openpep-filme-v2` do openpep-archive).
  A abertura usa duas tomadas Google Veo 3.1 geradas via OpenRouter a partir de
  quadros-chave do Gemini 3 Pro Image. O médico é um personagem gerado e não
  representa pessoa real; "Dr. Rafael" é fictício. A tela do notebook e as da
  consulta são capturas reais da alfa com dados sintéticos. As respostas do
  assistente na consulta são texto de demonstração escrito para o filme, não
  saída de um modelo. O final reaproveita cenas Veo do filme anterior. Trilha
  Google Lyria 3 Pro via OpenRouter e efeitos sonoros CC0 1.0. Os painéis de
  agentes são ilustração. Substitui o filme de 76 s (`openpep-76s.mp4`), que
  fica no histórico do repositório.
- Página `rx/`: `inicio.jpg`, `prescricao.jpg` e `assinatura.jpg` são capturas
  do ambiente de desenvolvimento do OpenPEP-Rx, sem dados de paciente.
  `openpep-rx-61s.mp4` e `filme-poster-rx-61s.jpg` vêm do projeto
  `media/openpep-rx-filme` do openpep-archive: trilha Google Lyria 3 Pro,
  efeitos CC0 1.0 e foto de talonário genérico cedida pelo autor. `mesa-rx.jpg`,
  a imagem de fundo, foi gerada com o ImageGen do ChatGPT em 22/11/2026 para a
  página anterior do Rx: mesa de madeira, notebook e folhas em branco, sem
  pessoas, texto ou marcas. O prompt integral está em
  `sites/openpep-rx-abertura/hero-prompt.txt` do repositório openpep-rx. As marcas ICP-Brasil e Anvisa/SNCR identificam as
  integrações.
- A seção IPS é uma ilustração HTML/CSS de evolução da interface, identificada
  na página. Não é uma captura da aplicação.
- Marca OpenPEP: [política própria](../LICENSES/LicenseRef-OpenPEP-Brand.txt).
  Marcas ICP-Brasil e Anvisa e formulários oficiais conservam seus respectivos
  direitos; sua presença não representa homologação ou endosso.
- Imagens geradas e audiovisual: [termos próprios](../LICENSES/LicenseRef-OpenPEP-Media.txt),
  separados da licença do código.
- Inter: OFL-1.1 em `assets/fonts/OFL.txt`. Tailwind: MIT em `TAILWIND-LICENSE.txt`.
