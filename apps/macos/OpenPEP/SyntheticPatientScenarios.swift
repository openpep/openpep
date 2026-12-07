// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

struct SyntheticPatientScenario {
  let name: String
  let age: Int
  let occupation: String
  let encounters: [SyntheticPatientEncounter]
  /// Narrativa fixa usada só pela demonstração de cardiologia; o Ensaio usa `SyntheticPatientWikiResponses`.
  var wiki = ""
}

struct SyntheticPatientEncounter {
  let daysAgo: Int
  let body: String
}

enum SyntheticPatientScenarios {
  static let patients: [SyntheticPatientScenario] = [
    SyntheticPatientScenario(
      name: "Helena Duarte",
      age: 34,
      occupation: "arquiteta",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: cefaleias recorrentes nos dias de prazo mais apertado no escritório.

        Helena relata episódios pulsáteis, geralmente no fim da tarde, associados a náusea leve e incômodo com luz. Não descreve início súbito, febre, alteração de força ou visão persistente. Dorme pouco nas semanas de entrega e costuma pular o almoço. Exame neurológico sem achados focais; sem rigidez de nuca.

        Plano: iniciar diário de sintomas, sono e refeições; organizar pausas durante o trabalho; retornar com o registro. Pendência: caracterizar frequência e possíveis gatilhos.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno para revisão do diário de cefaleia.

        Foram anotados quatro episódios no mês, todos após noites curtas ou muitas horas diante do computador. Refere melhora ao reduzir reuniões seguidas e manter uma garrafa de água à mesa. Sem sintomas neurológicos novos. Exame clínico geral sem alterações relevantes.

        Plano: manter as medidas de rotina e acrescentar avaliação oftalmológica, pois relata que a correção dos óculos parece antiga. Pendência: trazer o resultado da avaliação e seguir registrando os episódios.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento breve das cefaleias.

        Relata apenas um episódio leve desde a última consulta, em semana de viagem para obra. A avaliação oftalmológica foi agendada, mas ainda não realizada. Mantém pausas e refeições mais regulares; percebeu que isso ajuda também na disposição ao fim do dia. Sem sinais de alarme relatados.

        Plano: continuar o diário e as medidas combinadas; rever após a avaliação oftalmológica. Pendência: resultado da consulta de visão.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Caio Nascimento",
      age: 41,
      occupation: "cozinheiro",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: azia e sensação de queimação após o turno noturno.

        Caio trabalha em cozinha de restaurante e costuma fazer a refeição principal perto da meia-noite. Relata queimação retroesternal após comidas muito gordurosas, sem dificuldade para engolir, vômitos persistentes, perda de peso ou fezes escuras. Ao exame, está em bom estado geral; abdome flácido, sem dor localizada.

        Plano: ajustar o horário e o volume das refeições quando possível, observar alimentos associados e evitar deitar logo após comer. Pendência: acompanhar resposta e registrar qualquer sinal novo.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por desconforto digestivo.

        Relata redução da queimação ao fracionar a refeição do trabalho e diminuir frituras no fim do turno. Teve dois episódios após confraternizações mais longas. Nega dificuldade para engolir e perda de peso. Exame abdominal novamente sem alterações relevantes.

        Plano: manter as mudanças que foram viáveis na rotina do restaurante; discutir com a equipe de saúde se o quadro voltar a ser frequente. Pendência: verificar evolução durante semanas de maior movimento.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Revisão de hábitos e sintomas digestivos.

        Refere uma semana sem azia importante, mesmo em escala mais cheia. Passou a levar uma opção de lanche simples para não permanecer muitas horas sem comer. Não surgiram sintomas de alerta. Mantém preocupação de que o horário de trabalho dificulte a continuidade.

        Plano: consolidar a estratégia de refeições possíveis no turno e retorno se houver piora. Pendência: reavaliar em período de festas do restaurante.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Lívia Monteiro",
      age: 29,
      occupation: "professora de educação infantil",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: dor anterior no joelho esquerdo ao subir escadas e permanecer agachada na sala.

        Lívia relata início gradual há cerca de seis semanas, sem queda ou torção. A dor aparece principalmente depois de um dia inteiro com crianças pequenas e melhora com repouso. Nega travamento, inchaço importante, febre ou instabilidade. Exame mostra marcha preservada, sem derrame aparente, com desconforto à compressão patelofemoral e mobilidade preservada.

        Plano: adaptar temporariamente as atividades que pioram a dor, iniciar fisioterapia e retornar para avaliar função. Pendência: observar se há edema ou piora após esforço.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por dor no joelho esquerdo.

        Realizou sessões iniciais de fisioterapia e relata menor dor nas escadas. Ainda sente desconforto quando precisa ficar muito tempo agachada para atividades de roda. Não houve travamento nem edema. Exame mantém boa mobilidade e sem sinais inflamatórios locais.

        Plano: seguir com fortalecimento orientado e combinar com a escola pausas entre atividades no chão. Pendência: avaliar tolerância ao retorno gradual às caminhadas de fim de semana.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento funcional do joelho.

        Relata conseguir conduzir as aulas com menos interrupções e voltou a caminhar em trajeto curto no parque, sem aumento relevante da dor no dia seguinte. Continua evitando ficar agachada por tempo prolongado. Sem episódios de queda ou inchaço.

        Plano: prosseguir com fisioterapia e progressão orientada de atividades. Pendência: reavaliar se a adaptação na escola se mantém no próximo mês.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Rafael Pires",
      age: 52,
      occupation: "motorista de ônibus",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: cansaço ao final do dia e medidas de pressão elevadas em avaliação da empresa.

        Rafael trabalha em turnos alternados e relata sono fragmentado nas semanas de troca de escala. Trouxe anotações de medidas de pressão feitas no trabalho, algumas acima do habitual para ele. Refere dislipidemia identificada em exame ocupacional anterior e relata usar atorvastatina à noite, embora admita esquecer em dois ou três plantões por semana; não trouxe a caixa para conferir o esquema. Pai teve infarto aos 67 anos. Nega dor no peito, falta de ar, desmaio ou déficit neurológico. Após cinco minutos de repouso, a pressão foi 154/94 mmHg e 150/92 mmHg; frequência de 74 bpm, peso 96,4 kg e altura 1,73 m. Ausculta cardíaca e pulmonar sem achados adicionais.

        Plano: realizar registro residencial de pressão em horários combinados, rever padrão de sono e trazer exames já solicitados pelo serviço ocupacional. Pendência: diário de medidas e resultados laboratoriais.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno com registro de pressão e rotina de sono.

        O diário trouxe 18 medidas: nos dias de descanso, predominou entre 136–144/84–90 mmHg; após troca de escala, registrou valores de 150–156/92–96 mmHg. Relata ter reduzido bebidas energéticas usadas nos turnos longos, mas conta que voltou a consumi-las em dois plantões muito cheios. Trouxe exames ocupacionais de três semanas antes: glicemia de jejum 94 mg/dL, creatinina 0,88 mg/dL, potássio 4,2 mEq/L e LDL-colesterol 148 mg/dL. Diz tomar a medicação para colesterol “quase todo dia”, diferente da frequência de esquecimentos descrita na consulta anterior. Continua sem sintomas cardiovasculares ou neurológicos.

        Plano: manter o registro por mais duas semanas e organizar retorno com os exames ocupacionais. Pendência: confirmar se os valores se mantêm fora dos dias de troca de escala.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Revisão das anotações domiciliares.

        Rafael relata que as últimas seis medidas ficaram entre 134–142/82–88 mmHg após conseguir dois dias seguidos de descanso; hoje, após repouso, a pressão foi 138/86 mmHg. Ainda não recebeu o eletrocardiograma solicitado no exame ocupacional. Está tentando substituir parte das bebidas energéticas por água e lanches preparados em casa, mas relata que isso falhou no último turno extra. Não trouxe novamente a embalagem da atorvastatina para conferência.

        Plano: continuar o diário até receber os resultados e discutir a próxima etapa no retorno. Pendência: exames ocupacionais pendentes.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Marta Siqueira",
      age: 63,
      occupation: "bibliotecária aposentada",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: mãos ressecadas e prurido após reorganizar livros em casa.

        Marta passou várias semanas limpando uma biblioteca particular da família e relata piora do ressecamento após contato frequente com poeira e produtos de limpeza. Há placas secas nas mãos, sem febre, secreção ou lesões em outras áreas. Exame mostra pele ressecada e fissuras superficiais em alguns dedos, sem sinais de infecção local.

        Plano: reduzir contato direto com produtos irritantes, usar proteção nas tarefas e reforçar cuidados de barreira cutânea. Pendência: observar resposta e retorno se houver dor, secreção ou expansão das lesões.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por ressecamento das mãos.

        Refere diminuição do prurido e menos fissuras desde que passou a usar luvas em parte das tarefas. Ainda tem piora depois de lavar caixas antigas. Ao exame, restam áreas discretamente secas, sem vermelhidão intensa ou secreção.

        Plano: manter proteção e cuidados de barreira; dividir a organização do acervo em períodos menores. Pendência: revisar se consegue evitar os produtos que provocam piora.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento dermatológico das mãos.

        Marta relata pele praticamente íntegra e voltou a preparar conservas com a irmã, usando luvas nas etapas de limpeza. Não há dor, secreção ou novas fissuras. Diz que o incômodo diminuiu quando deixou de concentrar toda a organização em um único dia.

        Plano: manter as medidas preventivas e procurar reavaliação se as lesões retornarem. Pendência: nenhuma consulta programada; acompanhar conforme sintomas.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Otávio Lemos",
      age: 47,
      occupation: "fotógrafo",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: dificuldade para manter o sono desde o início de uma exposição importante.

        Otávio relata despertar de madrugada pensando em prazos e edição de imagens. Durante o dia, sente cansaço e se apoia em café até o fim da tarde. Nega uso de outras substâncias para dormir, humor persistentemente deprimido ou pensamentos de autoagressão. Exame clínico geral sem alterações agudas.

        Plano: estabelecer horário de desligamento do trabalho, reduzir cafeína no fim do dia e registrar horários de sono. Pendência: avaliar impacto das mudanças após o período de montagem da exposição.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno sobre sono e sobrecarga de trabalho.

        Conseguiu deixar o computador fora do quarto na maior parte dos dias e reduziu o café após o almoço. Ainda desperta em duas noites por semana, principalmente quando recebe mensagens de clientes à noite. Mantém apetite e atividades habituais; sem queixas de humor persistente.

        Plano: manter rotina de desaceleração e silenciar notificações profissionais após o horário combinado. Pendência: observar o sono depois da abertura da exposição.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Revisão após a abertura da exposição.

        Relata alívio da pressão de prazo e sono mais contínuo em cinco das últimas sete noites. Voltou a caminhar pela manhã com o vizinho, atividade que havia interrompido. Ainda teme retomar o padrão de mensagens noturnas quando aceitar novos trabalhos.

        Plano: preservar limites de horário e caminhar quando a agenda permitir. Pendência: revisar manutenção da rotina em retorno de acompanhamento.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Beatriz Campos",
      age: 38,
      occupation: "engenheira ambiental",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: congestão nasal e espirros em visitas a uma estação de tratamento.

        Beatriz relata nariz entupido, espirros e coceira ocular ao acompanhar vistorias em área com muito pó. Os sintomas melhoram nos fins de semana em casa. Nega falta de ar, chiado, febre ou dor facial intensa. Exame mostra mucosa nasal irritada, sem secreção purulenta; ausculta pulmonar sem ruídos adicionais.

        Plano: registrar exposição e sintomas, revisar o uso de equipamentos de proteção no trabalho e manter reavaliação se houver sintomas respiratórios baixos. Pendência: verificar se os equipamentos disponíveis se ajustam adequadamente.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por sintomas nasais relacionados ao trabalho.

        Passou a usar proteção respiratória durante toda a vistoria e refere redução clara dos espirros. Teve uma crise mais intensa em dia de vento forte, quando o equipamento não foi usado desde o início. Sem falta de ar ou chiado. Exame sem alterações pulmonares.

        Plano: manter o equipamento desde a chegada ao local e discutir com a empresa uma opção de melhor ajuste. Pendência: acompanhar sintomas na próxima sequência de vistorias.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Revisão após nova rodada de campo.

        Refere apenas coceira ocular leve em uma vistoria longa; não teve congestão importante nem episódios fora do trabalho. A empresa forneceu um modelo de proteção que se adapta melhor ao rosto. Sem sintomas respiratórios baixos relatados.

        Plano: continuar as medidas no campo e registrar possíveis recorrências. Pendência: retorno conforme necessidade após período mais seco.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Samuel Freitas",
      age: 56,
      occupation: "marceneiro",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: dor lombar após encomenda com muitas peças grandes.

        Samuel relata dor lombar de início após vários dias carregando placas de madeira, sem queda ou trauma direto. Teve episódio semelhante há quatro anos, que melhorou após reduzir a carga por algumas semanas. Usa paracetamol apenas em dias de maior incômodo, sem frequência fixa, e nega outros medicamentos contínuos. A dor piora ao final da jornada e melhora ao descansar. Nega febre, perda de força, dormência em sela, alteração urinária ou dor irradiada persistente. Exame mostra sensibilidade muscular lombar, flexão limitada pela dor a cerca de 60 graus e marcha preservada, sem déficit neurológico observado.

        Plano: adaptar temporariamente o transporte de peças, iniciar fisioterapia e manter-se ativo dentro do tolerado. Pendência: rever evolução funcional e sinais de alarme.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por dor lombar.

        Refere melhora parcial com seis sessões de fisioterapia e uso de carrinho para movimentar parte das peças. Diz ter faltado a duas sessões por precisar entregar uma encomenda. Ainda piora quando trabalha sozinho em encomendas pesadas e usou paracetamol em quatro dias nas últimas duas semanas. Não houve irradiação, fraqueza ou alteração urinária. Exame mantém marcha e força preservadas; flexão alcança aproximadamente 75 graus, ainda com desconforto ao final do movimento.

        Plano: continuar fisioterapia e planejar ajuda para cargas maiores. Pendência: avaliar se a dor interfere no sono ou retorna nos dias sem oficina.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento da lombalgia.

        Samuel relata que conseguiu concluir uma encomenda menor sem crise forte ao dividir a carga com um ajudante. Dorme melhor e não refere irradiação ou perda de força. Na última semana não usou analgésico. Pretende reorganizar a oficina para deixar materiais pesados mais acessíveis, mas ainda não comprou o segundo carrinho que havia considerado necessário.

        Plano: manter exercícios orientados e as adaptações de trabalho. Pendência: reavaliar após a reorganização da oficina.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Nina Azevedo",
      age: 26,
      occupation: "designer de interiores",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: lesões de pele na face antes de apresentações para clientes.

        Nina relata aparecimento de pápulas e inflamação na região do queixo e mandíbula, percebidas sobretudo em semanas de maior ansiedade e quando dorme com maquiagem após visitas externas. Usa um gel de limpeza e um hidratante sem fragrância que comprou por conta própria; diz ter suspendido um produto com ácidos após ardor e descamação, sem lesões em outras áreas. Nega reação medicamentosa conhecida. Exame mostra 11 pápulas e três pústulas pequenas na região mandibular, sem nódulos profundos ou sinais de infecção extensa.

        Plano: simplificar a rotina de limpeza, evitar manipular as lesões e registrar produtos usados. Pendência: observar resposta antes de introduzir novos cosméticos.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por lesões faciais.

        Refere menos inflamação depois de retirar a maquiagem ao chegar em casa e parar de alternar muitos produtos. Teve piora pontual antes de uma apresentação importante, quando voltou a usar a base antiga por dois dias; depois suspendeu novamente. Mantém o gel e o hidratante na maior parte dos dias, mas esqueceu ambos em uma viagem de trabalho. Ao exame, há cinco pápulas ativas, uma pústula pequena e marcas residuais discretas, sem lesões profundas.

        Plano: manter rotina simples e discutir fatores de estresse que coincidem com as crises. Pendência: acompanhar marcas residuais e frequência das novas lesões.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento da pele facial.

        Nina relata duas pequenas lesões novas no período, sem piora disseminada. Diz que deixou lenços e itens de limpeza na mochila para os dias de visita e manteve a rotina em todos os dias, exceto em uma noite de evento. Ao exame, há duas pápulas pequenas e marcas residuais; não há pústulas ou nódulos. Está satisfeita com a melhora e prefere não testar produtos adicionais por enquanto.

        Plano: manter a rotina atual e reavaliar se houver nova piora. Pendência: acompanhar impacto de períodos de apresentação na pele.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Dora Valença",
      age: 71,
      occupation: "florista",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 90, body: """
        Motivo: inchaço leve nos tornozelos no fim de dias de feira.

        Dora trabalha em pé preparando arranjos e relata edema discreto ao final de feiras longas, que melhora pela manhã. Tem hipertensão acompanhada em outro serviço e diz usar losartana pela manhã; não soube informar a dose nem levou a lista, pois separa os comprimidos em uma caixa sem rótulo. Nega falta de ar, dor no peito, dor unilateral intensa ou feridas nas pernas. Pressão de 132/78 mmHg, frequência de 68 bpm e peso de 62,1 kg. Exame mostra edema maleolar discreto bilateral ao fim da tarde, pele íntegra e pulsos presentes.

        Plano: alternar períodos em pé e sentada, fazer pausas com elevação das pernas quando possível e trazer a lista dos medicamentos que usa em casa. Pendência: confirmar medicações de uso contínuo e acompanhar a variação do edema.
        """),
        SyntheticPatientEncounter(daysAgo: 30, body: """
        Retorno por edema em tornozelos.

        Relata menor inchaço ao usar um banco alto entre os atendimentos e ao terminar a feira mais cedo duas vezes por semana. Trouxe uma lista antiga com losartana e um segundo comprimido “para circulação”, mas diz que o segundo pode ter sido suspenso há meses; a filha acredita que ela ainda o toma. Exames trazidos do outro serviço, datados de dois meses antes, registram creatinina 0,79 mg/dL, sódio 140 mEq/L e potássio 4,4 mEq/L. Pressão de 128/76 mmHg e peso de 61,8 kg. Não houve falta de ar, dor torácica ou assimetria importante.

        Plano: manter as pausas e combinar revisão da lista de medicamentos com o serviço que acompanha a pressão. Pendência: registrar dias de maior edema e levar lista atualizada ao próximo retorno.
        """),
        SyntheticPatientEncounter(daysAgo: 7, body: """
        Acompanhamento breve do edema.

        Dora relata que o inchaço ficou restrito a um dia de feira prolongada e cedeu após repouso. A filha encontrou foto de uma receita recente apenas com losartana, mas Dora afirma que ainda tem uma cartela do outro comprimido em casa; a conciliação segue incompleta. Pressão de 130/78 mmHg, peso de 61,9 kg e edema maleolar mínimo bilateral no fim do dia. Exame sem feridas ou assimetria importante; mantém ausência de sintomas respiratórios relatados.

        Plano: continuar as adaptações no trabalho e trazer a lista atualizada quando disponível. Pendência: conciliação da medicação referida com o serviço de acompanhamento.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Nélvia Brumal",
      age: 62,
      occupation: "relojoeira",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 721, body: """
        Motivo: revisão do diabetes tipo 2, da pressão alta e do colesterol alto.

        Nélvia usa metformina de liberação imediata 500 mg no café da manhã e no jantar e losartana 50 mg pela manhã, ambas por via oral, e diz tomar sinvastatina à noite, sem saber a dose. Relata urticária generalizada menos de uma hora após tomar dipirona, sem falta de ar ou desmaio. Parou de fumar há nove anos, após 10 maços-ano, toma uma taça de vinho em alguns fins de semana e bebe uma xícara de chá de erva-doce à noite. Caminha duas vezes por semana e costuma atrasar o almoço quando está sozinha no balcão da oficina. Pressão de 142/86 mmHg, peso de 78,4 kg e exames desta consulta com HbA1c de 8,1%, creatinina de 0,81 mg/dL e LDL de 143 mg/dL.

        Plano: combinar pausas para refeições e manter o tratamento até conferir as embalagens. Pendência: trazer a receita do remédio para colesterol.
        """),
        SyntheticPatientEncounter(daysAgo: 568, body: """
        Motivo: diarreia e conciliação dos medicamentos.

        A filha trouxe a receita e a cartela de atorvastatina 20 mg, um comprimido à noite, via oral, e confirma que esse é o medicamento que Nélvia já tomava quando referiu sinvastatina. Nélvia relata fezes líquidas após as duas tomadas de metformina, sem sangue ou febre, e conseguiu regularizar os horários das refeições. Exames da véspera mostram HbA1c de 7,2% e LDL de 101 mg/dL, com pressão de 132/80 mmHg e abdome indolor na consulta. A carteira registra vacina contra influenza aplicada há quatro dias.

        Plano: suspender a metformina de liberação imediata pela diarreia e iniciar a formulação de liberação prolongada, 500 mg por via oral no café da manhã e no jantar. Pendência: conferir tolerância à nova formulação.
        """),
        SyntheticPatientEncounter(daysAgo: 369, body: """
        Motivo: formigamento noturno na mão direita.

        A diarreia cessou na primeira semana após a troca da metformina. O formigamento atinge polegar, indicador e dedo médio, acorda Nélvia à noite e dificulta segurar as peças pequenas na bancada. Exame com manobra de Phalen positiva à direita, força preservada e sensibilidade dos pés normal ao monofilamento. O quadro é compatível com Síndrome do túnel do carpo (G56.0) à direita.

        Plano: usar órtese noturna em posição neutra, ajustar a altura da bancada e solicitar eletroneuromiografia. Pendência: avaliar a resposta à órtese e trazer o exame.
        """),
        SyntheticPatientEncounter(daysAgo: 221, body: """
        Motivo: retorno do formigamento e revisão do controle metabólico.

        Nélvia não fez a eletroneuromiografia porque não conseguiu fechar a oficina no horário marcado. A órtese reduziu os despertares, mas ela ainda derruba peças pequenas e tem discreta redução de força de oposição do polegar direito ao exame. Nos exames da véspera, a HbA1c foi de 7,8% e a creatinina de 0,85 mg/dL, com pressão de 130/78 mmHg na consulta sob losartana para Hipertensão essencial (primária). A carteira registra reforço de dupla adulto aplicado no dia da consulta.

        Plano: aumentar a metformina de liberação prolongada para 1.000 mg por via oral no café da manhã e no jantar, manter a órtese e encaminhar para avaliação da mão. Pendência: reagendar a eletroneuromiografia em horário em que a filha possa cobrir o balcão.
        """),
        SyntheticPatientEncounter(daysAgo: 66, body: """
        Motivo: retorno após cirurgia da mão direita.

        A eletroneuromiografia realizada há cerca de dez semanas confirmou compressão do nervo mediano no punho direito, e a descompressão do túnel do carpo foi realizada há vinte e dois dias. Voltou a manipular peças pequenas, sem dormência noturna, e a incisão está cicatrizada, com força de oposição preservada. Os exames desta consulta mostram HbA1c de 8,1%, creatinina de 0,86 mg/dL e LDL de 88 mg/dL. Relata voltar a atrasar refeições e esquecer algumas tomadas de metformina ao reabrir a oficina.

        Plano: ajustar os horários das tomadas com as refeições e manter a metformina de liberação prolongada, a losartana e a atorvastatina nas doses atuais. Pendência: repetir a HbA1c e atualizar a vacina contra COVID-19.
        """),
        SyntheticPatientEncounter(daysAgo: 4, body: """
        Motivo: diabetes acima da meta após revisão da rotina de trabalho.

        Nélvia relata tomar a metformina nas duas refeições desde o último retorno, mas a HbA1c desta consulta subiu para 8,4%, com creatinina de 0,88 mg/dL e taxa de filtração glomerular estimada de 74 mL/min/1,73 m². Diabetes mellitus não-insulino-dependente - sem complicações (E11.9) permanece sem complicação documentada, e ela segue sem formigamento na mão operada. Ao exame, pressão de 128/76 mmHg, peso de 77,9 kg e pés com pele íntegra.

        Plano: iniciar empagliflozina 10 mg por via oral pela manhã, com orientação sobre hidratação e sintomas geniturinários, e manter os demais medicamentos. Pendência: revisar tolerância, repetir HbA1c em três meses e confirmar a atualização da vacina contra COVID-19.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Olvério Cascalume",
      age: 69,
      occupation: "restaurador de instrumentos de corda",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 718, body: """
        Motivo: tosse seca e sonolência ao trabalhar na bancada.

        Olvério tem Rinite crônica e refluxo com azia após o jantar, usa omeprazol 20 mg por via oral antes do café da manhã e dexclorfeniramina 2 mg por via oral à noite, que o deixa sonolento na manhã seguinte. Nega alergias medicamentosas, alimentares e a vacinas. Refere usar dois jatos de uma bombinha que chama de fenoterol quando chia, sem saber a concentração, e toma uma xícara de chá de gengibre à noite. Parou de fumar há 12 anos após 18 maços-ano, toma uma cerveja aos sábados e caminha 25 minutos em três dias da semana. À ausculta há sibilos leves após expiração forçada, com saturação de 97% em ar ambiente.

        Plano: suspender a dexclorfeniramina pela sonolência, iniciar budesonida nasal 32 µg por jato, um jato em cada narina pela manhã, e solicitar espirometria com broncodilatador. Pendência: trazer a bombinha e registrar sintomas nos dias em que lixa instrumentos.
        """),
        SyntheticPatientEncounter(daysAgo: 548, body: """
        Motivo: retorno por tosse e chiado durante o lixamento.

        A sonolência desapareceu após a suspensão da dexclorfeniramina, e o nariz está menos obstruído com a budesonida nasal. A filha trouxe a bombinha e confirmou que é salbutamol 100 µg por jato, com dois jatos por via inalatória nas crises, corrigindo o relato anterior de fenoterol. Olvério não fez a espirometria porque precisou terminar uma encomenda, e hoje a ausculta está sem sibilos, com saturação de 97% em ar ambiente. A carteira registra vacina contra influenza aplicada há quatro dias.

        Plano: manter a budesonida nasal e revisar a técnica com o espaçador e a extração de pó na oficina. Pendência: reagendar a espirometria e trazer o registro dos dias com chiado.
        """),
        SyntheticPatientEncounter(daysAgo: 355, body: """
        Motivo: revisão da espirometria e dos episódios de chiado.

        O chiado ocorre em dois a três dias da semana, principalmente ao lixar, e cede com salbutamol. Na espirometria com broncodilatador realizada há cinco dias, o VEF1 passou de 1,82 L para 2,12 L, aumento de 300 mL e 16%, e a relação VEF1/CVF passou de 0,64 para 0,73. Há sibilos expiratórios esparsos, sem esforço respiratório, e saturação de 96% em ar ambiente. A variação dos sintomas e a resposta ao broncodilatador sustentam o diagnóstico de Asma não especificada (J45.9).

        Plano: iniciar budesonida/formoterol 160/4,5 µg por inalação, uma inalação pela manhã e outra à noite, e manter o salbutamol para alívio. Pendência: verificar técnica, adesão e sintomas fora da oficina.
        """),
        SyntheticPatientEncounter(daysAgo: 180, body: """
        Motivo: revisão do controle respiratório e da azia.

        Olvério passou dez dias fora da oficina sem chiado e, desde que voltou, precisou do salbutamol em dois dias de lixamento. Antecipou o jantar e segue com omeprazol, com azia rara, e os sintomas nasais estão controlados. Exame com ausculta limpa e saturação de 97% em ar ambiente. A carteira registra dose de vacina contra COVID-19 aplicada há poucos dias.

        Plano: manter o inalador de manutenção, o salbutamol de resgate e as medidas para reduzir poeira no trabalho. Pendência: atualizar o reforço de dupla adulto e comparar os sintomas entre trabalho e folgas.
        """),
        SyntheticPatientEncounter(daysAgo: 49, body: """
        Motivo: aumento do uso da bombinha de resgate.

        O exaustor da oficina quebrou e Olvério voltou a lixar por períodos prolongados, com salbutamol em quatro dias na última semana e dois despertares por chiado. Conta que esqueceu o inalador de manutenção à noite em vários dias de entrega. O diário registra pico de fluxo expiratório de 320 L/min após o turno no dia da consulta, ante 410 L/min numa folga na véspera. Exame com sibilos expiratórios discretos, fala preservada e saturação de 96% em ar ambiente.

        Plano: interromper o lixamento até reparar a extração de pó, retomar o inalador de manutenção nos dois horários e registrar o uso do resgate. Pendência: revisar os sintomas após regularizar o inalador e providenciar avaliação da relação com o trabalho.
        """),
        SyntheticPatientEncounter(daysAgo: 5, body: """
        Motivo: persistência do chiado apesar da regularização do tratamento.

        A extração de pó foi reparada e Olvério demonstra a técnica correta, com uso diário do inalador de manutenção confirmado pelo registro das tomadas. Ainda precisa de salbutamol em quatro dias por semana e voltou a despertar com chiado mesmo em um dia de folga. Exame com sibilos expiratórios leves e saturação de 96% em ar ambiente, sem esforço respiratório.

        Plano: aumentar a budesonida/formoterol 160/4,5 µg para duas inalações pela manhã e duas à noite e manter salbutamol apenas para resgate. Pendência: reavaliar o controle em duas semanas, concluir a avaliação da exposição no trabalho e atualizar o reforço de dupla adulto.
        """),
      ]
    ),
    SyntheticPatientScenario(
      name: "Tavira Nimbel",
      age: 80,
      occupation: "artesã de mosaicos",
      encounters: [
        SyntheticPatientEncounter(daysAgo: 724, body: """
        Motivo: revisão da tireoide e dor no joelho esquerdo ao descer escadas.

        Tavira diz tomar levotiroxina 75 µg por via oral em jejum pela “tireoide preguiçosa” e paracetamol por via oral de vez em quando, sem saber a dose. Toma uma xícara de chá de camomila antes de dormir, nunca fumou, bebe vinho só em festas e caminha cerca de 20 minutos em dias alternados. Trabalha sentada com mosaicos e sente mais dor ao se levantar depois de muito tempo com o joelho dobrado. Ao exame há crepitação sem derrame, e os exames da véspera mostram TSH de 5,7 mUI/L e T4 livre de 1,02 ng/dL.

        Plano: programar fisioterapia para a Gonartrose não especificada e rever o uso da levotiroxina antes de mudar a dose. Pendência: trazer as embalagens dos comprimidos e repetir TSH e T4 livre.
        """),
        SyntheticPatientEncounter(daysAgo: 553, body: """
        Motivo: conciliação da levotiroxina e revisão da dor no joelho.

        A filha trouxe a receita e a cartela, ambas de levotiroxina 50 µg, e Tavira confirmou que toma um comprimido por via oral em jejum, 30 minutos antes do café. Ela não fez os exames da tireoide porque precisou faltar à coleta para entregar uma encomenda. Trouxe também paracetamol de 500 mg, do qual toma um comprimido por via oral até duas vezes no dia quando a dor piora. Exame com crepitação sem derrame e marcha preservada, com vacina contra influenza registrada há quatro dias.

        Plano: manter a dose de levotiroxina confirmada na cartela e retomar as caminhadas curtas com orientação da fisioterapia. Pendência: remarcar os exames da tireoide e realizar a densitometria óssea.
        """),
        SyntheticPatientEncounter(daysAgo: 366, body: """
        Motivo: revisão dos exames de tireoide e da densitometria.

        Nos exames da véspera, o TSH foi de 9,2 mUI/L, o T4 livre de 0,74 ng/dL, a creatinina de 0,86 mg/dL e o cálcio total de 9,3 mg/dL. A densitometria realizada há nove dias mostrou escore T de −2,7 na coluna lombar e de −2,2 no colo femoral, compatível com Osteoporose pós-menopáusica (M81.0), sem fratura prévia relatada. Tavira refere constipação e confirma tomada regular da levotiroxina em jejum, com frequência cardíaca de 64 bpm e peso de 56,8 kg no exame.

        Plano: aumentar a levotiroxina para 62,5 µg por via oral em jejum e iniciar alendronato 70 mg por via oral uma vez por semana, em jejum e com água. No dia do alendronato, tomá-lo primeiro, permanecer ereta e aguardar 30 minutos antes da levotiroxina. Acrescentar colecalciferol 1.000 UI por via oral diariamente no almoço e revisar o aporte de cálcio pela alimentação. Pendência: repetir TSH e T4 livre após seis a oito semanas e revisar a tolerância ao alendronato.
        """),
        SyntheticPatientEncounter(daysAgo: 195, body: """
        Motivo: desconforto após o comprimido semanal e piora da visão para trabalhos finos.

        Tavira suspendeu o alendronato após quatro doses, pois sentia queimação no peito ao engolir no dia da tomada, sintoma que cessou após a suspensão. Segue com levotiroxina 62,5 µg e colecalciferol 1.000 UI nas doses combinadas, e os exames feitos há catorze semanas mostram TSH de 3,6 mUI/L e T4 livre de 1,13 ng/dL. A oftalmologia encontrou catarata bilateral, mais densa à direita, e Tavira precisou reduzir os trabalhos com peças pequenas. A carteira registra reforço de dupla adulto aplicado há cinco dias.

        Plano: manter o alendronato suspenso, avaliar outra opção para a osteoporose e seguir com a programação da cirurgia de catarata à direita. Pendência: definir o tratamento da osteoporose e atualizar a vacina contra COVID-19.
        """),
        SyntheticPatientEncounter(daysAgo: 57, body: """
        Motivo: retorno após cirurgia de catarata e revisão da dor no joelho.

        Realizou facoemulsificação com implante de lente intraocular no olho direito há dezesseis dias e voltou a encaixar peças pequenas, com acuidade corrigida de 20/25 nesse olho no retorno de dois dias atrás. Persiste ofuscamento no olho esquerdo por catarata, e a queimação ao engolir não voltou. A dor no joelho esquerdo agora limita a caminhada a um quarteirão, com crepitação ao movimento, flexão de 105 graus e ausência de calor ou derrame ao exame.

        Plano: retomar a fisioterapia com foco em força e equilíbrio e manter o acompanhamento oftalmológico do olho esquerdo. Pendência: rever o tratamento da osteoporose e confirmar a atualização da vacina contra COVID-19.
        """),
        SyntheticPatientEncounter(daysAgo: 3, body: """
        Motivo: revisão da mobilidade e do Hipotireoidismo não especificado.

        Tavira segue com levotiroxina 62,5 µg em jejum e colecalciferol 1.000 UI no almoço, ambos por via oral, e usa paracetamol 500 mg por via oral até duas vezes no dia em dias de dor. Nesta consulta, o TSH foi de 3,4 mUI/L, o T4 livre de 1,10 ng/dL e o peso foi de 56,5 kg. A dor no joelho esquerdo agora aparece também nas pausas do trabalho, com marcha antálgica, flexão de 95 graus e sem derrame. A visão do olho direito continua boa para o trabalho, mas o ofuscamento à esquerda segue incomodando ao sair de casa.

        Plano: manter as doses atuais, solicitar radiografia do joelho com carga e antecipar o retorno para avaliar a perda funcional. Pendência: definir a opção para osteoporose após a suspensão do alendronato, reavaliar a catarata à esquerda e atualizar a vacina contra COVID-19.
        """),
      ]
    ),
  ]
}
