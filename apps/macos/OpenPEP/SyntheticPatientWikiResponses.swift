// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Wiki e IPS da demonstração Ensaio, escritos pelo Claude (claude-opus-5-5, pelo Claude Code)
/// em 29/11/2026 no contrato `openpep/patient-wiki-pt-BR@4`, a partir das fontes exatas que o
/// aplicativo monta para cada cenário de `SyntheticPatientScenarios`, na mesma ordem.
///
/// Em `facts[].date`, `@F#` significa a data da consulta finalizada F#. O seeder resolve esse
/// marcador ao semear, porque as datas das consultas dependem do dia em que a demo é criada.
/// Depois disso, as respostas passam pelo mesmo decode e binder usados com a OpenAI.
enum SyntheticPatientWikiResponses {
  static let model = "claude-opus-5-5"
  static let reviewer = "Versão de demonstração"

  /// Uma resposta por cenário, na ordem de `SyntheticPatientScenarios.patients`.
  static let responses: [String] = [
    // Helena Duarte
    #"""
    {
      "overview": {"text": "Cefaleia recorrente ligada a sono curto e prazos, em melhora; aguarda avaliação oftalmológica.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Arquiteta, com semanas de entrega em que dorme pouco e costuma pular o almoço.", "sources": ["F1", "F4"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Cefaleias recorrentes, pulsáteis, no fim da tarde, com náusea leve e incômodo com luz, nos dias de prazo mais apertado. Sem início súbito, febre, alteração de força ou visão persistente; exame neurológico sem achados focais e sem rigidez de nuca.", "sources": ["F4"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "O diário registrou quatro episódios em um mês, todos após noites curtas ou muitas horas diante do computador. Na consulta seguinte, relatou apenas um episódio leve, em semana de viagem para obra, sem sinais de alarme.", "sources": ["F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Melhora associada a pausas no trabalho, menos reuniões seguidas, garrafa de água à mesa e refeições mais regulares, que também ajudaram na disposição ao fim do dia.", "sources": ["F3", "F2"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Manter o diário de sintomas e as medidas de rotina. A avaliação oftalmológica foi agendada, por correção dos óculos possivelmente antiga, mas ainda não foi realizada.", "sources": ["F3", "F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Cefaleia recorrente", "text": "Episódios pulsáteis no fim da tarde, com náusea leve e incômodo com luz, associados a prazos, sono curto e muitas horas ao computador. Sem sinais neurológicos de alarme documentados.", "source": "F4", "quote": "Helena relata episódios pulsáteis, geralmente no fim da tarde, associados a náusea leve e incômodo com luz.", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "procedure", "label": "Avaliação oftalmológica", "text": "Agendada por correção dos óculos possivelmente antiga; ainda não realizada.", "source": "F2", "quote": "A avaliação oftalmológica foi agendada, mas ainda não realizada.", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "planned", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Sono reduzido em semanas de entrega", "text": "Dorme pouco nas semanas de entrega de projetos.", "source": "F4", "quote": "Dorme pouco nas semanas de entrega", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "sleep"}},
        {"kind": "socialHistory", "label": "Refeições irregulares", "text": "Costumava pular o almoço; depois passou a manter refeições mais regulares.", "source": "F4", "quote": "costuma pular o almoço", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "diet"}}
      ]
    }
    """#,
    // Caio Nascimento
    #"""
    {
      "overview": {"text": "Azia após o turno noturno, controlada com refeições fracionadas; reavaliar em período de festas.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Cozinheiro de restaurante, faz a refeição principal perto da meia-noite e se preocupa com o impacto do horário de trabalho na rotina.", "sources": ["F1", "F4", "F2"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Queimação retroesternal após comidas muito gordurosas no turno noturno, sem dificuldade para engolir, vômitos persistentes, perda de peso ou fezes escuras. Abdome sem alterações nos exames.", "sources": ["F4", "F3"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Houve redução da queimação ao fracionar a refeição do trabalho e diminuir frituras, com dois episódios após confraternizações longas. Na última consulta, relatou uma semana sem azia importante, mesmo em escala mais cheia.", "sources": ["F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Passou a levar um lanche simples para não ficar muitas horas sem comer e evita deitar logo após comer.", "sources": ["F2", "F4"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Consolidar as refeições possíveis no turno e retornar se houver piora. Reavaliar no período de festas do restaurante.", "sources": ["F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Azia e queimação retroesternal", "text": "Queimação retroesternal após comidas muito gordurosas, ligada ao turno noturno; melhora com refeições fracionadas e menos frituras. Sem sinais de alerta.", "source": "F4", "quote": "Relata queimação retroesternal após comidas muito gordurosas", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Refeição principal perto da meia-noite", "text": "Faz a refeição principal perto da meia-noite no trabalho; passou a fracionar a refeição e levar lanche simples.", "source": "F4", "quote": "costuma fazer a refeição principal perto da meia-noite", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "diet"}},
        {"kind": "socialHistory", "label": "Trabalho em cozinha no turno noturno", "text": "Trabalha em cozinha de restaurante, em turno noturno.", "source": "F4", "quote": "Caio trabalha em cozinha de restaurante", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "other"}}
      ]
    }
    """#,
    // Lívia Monteiro
    #"""
    {
      "overview": {"text": "Dor patelofemoral no joelho esquerdo em melhora com fisioterapia e adaptação das atividades na escola.", "sources": ["F3", "F4", "F5"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Professora de educação infantil; a dor surge depois de um dia inteiro com crianças pequenas e ao ficar agachada nas atividades de roda.", "sources": ["F1", "F5", "F4"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Dor anterior no joelho esquerdo de início gradual, ao subir escadas e permanecer agachada, sem queda ou torção. Exame com desconforto à compressão patelofemoral, marcha e mobilidade preservadas.", "sources": ["F5"]}]},
        {"topic": "medications", "paragraphs": [{"text": "Iniciou fisioterapia com fortalecimento orientado, com menor dor nas escadas.", "sources": ["F5", "F4"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Sem travamento, inchaço, quedas ou instabilidade ao longo do acompanhamento. Na última consulta, conduzia as aulas com menos interrupções e caminhava em trajeto curto sem piora no dia seguinte.", "sources": ["F4", "F3"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Prosseguir com fisioterapia e progressão orientada de atividades, com pausas entre atividades no chão. Reavaliar no próximo mês se a adaptação na escola se mantém.", "sources": ["F4", "F3"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Dor anterior no joelho esquerdo", "text": "Dor ao subir escadas e ao permanecer agachada, de início gradual há cerca de seis semanas na primeira consulta, com desconforto à compressão patelofemoral. Em melhora com fisioterapia.", "source": "F5", "quote": "dor anterior no joelho esquerdo ao subir escadas e permanecer agachada na sala", "date": "@F5", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "current", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "procedure", "label": "Fisioterapia", "text": "Sessões de fisioterapia com fortalecimento orientado, com menor dor nas escadas.", "source": "F4", "quote": "Realizou sessões iniciais de fisioterapia e relata menor dor nas escadas.", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Caminhadas", "text": "Voltou a caminhar em trajeto curto no parque, sem aumento relevante da dor no dia seguinte.", "source": "F3", "quote": "voltou a caminhar em trajeto curto no parque", "date": "@F3", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "activity"}}
      ]
    }
    """#,
    // Rafael Pires
    #"""
    {
      "overview": {"text": "Pressão elevada e dislipidemia em acompanhamento, com turnos alternados; aguarda eletrocardiograma ocupacional.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Motorista de ônibus em turnos alternados, com sono fragmentado nas semanas de troca de escala. Pai teve infarto aos 67 anos.", "sources": ["F1", "F4"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Medidas de pressão elevadas em avaliação da empresa e dislipidemia identificada em exame ocupacional anterior. Sem dor no peito, falta de ar, desmaio ou déficit neurológico.", "sources": ["F4", "F3"]}]},
        {"topic": "medications", "paragraphs": [{"text": "Relata usar atorvastatina à noite, mas admitiu esquecer em dois ou três plantões por semana; depois disse tomar quase todo dia. Dose e esquema não conferidos, pois a embalagem ainda não foi trazida.", "sources": ["F4", "F3", "F2"]}]},
        {"topic": "results", "paragraphs": [{"text": "Exames ocupacionais trazidos no retorno: glicemia de jejum 94 mg/dL, creatinina 0,88 mg/dL, potássio 4,2 mEq/L e LDL-colesterol 148 mg/dL. O eletrocardiograma solicitado no exame ocupacional ainda não foi recebido.", "sources": ["F3", "F2"]}]},
        {"topic": "examination", "paragraphs": [{"text": "Na primeira consulta, pressão de 154/94 e 150/92 mmHg após repouso, frequência 74 bpm, peso 96,4 kg e altura 1,73 m. O diário mostrou 136–144/84–90 mmHg nos dias de descanso e 150–156/92–96 mmHg após troca de escala; as últimas seis medidas ficaram entre 134–142/82–88 mmHg, e no consultório 138/86 mmHg.", "sources": ["F4", "F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Tenta substituir bebidas energéticas por água e lanches preparados em casa, mas voltou a consumi-las em plantões cheios e no último turno extra.", "sources": ["F3", "F2"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Continuar o diário de pressão até receber os resultados pendentes e discutir a próxima etapa no retorno.", "sources": ["F2"]}]},
        {"topic": "conflicts", "paragraphs": [{"text": "A adesão à atorvastatina diverge entre consultas: esquecimentos em dois ou três plantões por semana em uma, quase todo dia na seguinte.", "sources": ["F4", "F3"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Medidas de pressão elevadas", "text": "Pressão elevada em avaliação da empresa e no consultório, com variação ligada à troca de escala; em acompanhamento por diário, sem diagnóstico registrado.", "source": "F4", "quote": "Após cinco minutos de repouso, a pressão foi 154/94 mmHg e 150/92 mmHg", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "problem", "label": "Dislipidemia", "text": "Dislipidemia identificada em exame ocupacional anterior; LDL-colesterol 148 mg/dL em exame recente.", "source": "F4", "quote": "Refere dislipidemia identificada em exame ocupacional anterior", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "chronic", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "medication", "label": "Atorvastatina", "text": "Uso relatado à noite, com esquecimentos em plantões; dose não conferida.", "source": "F4", "quote": "relata usar atorvastatina à noite, embora admita esquecer em dois ou três plantões por semana", "date": "", "clinicalStatus": "active", "certainty": "unknown", "medicationUse": "reported", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "à noite", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "measurement", "label": "Peso", "text": "Peso 96,4 kg na primeira consulta.", "source": "F4", "quote": "peso 96,4 kg", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "weight", "value": "96.4", "unit": "kg", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "LDL-colesterol", "text": "LDL-colesterol 148 mg/dL em exame ocupacional.", "source": "F3", "quote": "LDL-colesterol 148 mg/dL", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Glicemia de jejum", "text": "Glicemia de jejum 94 mg/dL em exame ocupacional.", "source": "F3", "quote": "glicemia de jejum 94 mg/dL", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Creatinina", "text": "Creatinina 0,88 mg/dL em exame ocupacional.", "source": "F3", "quote": "creatinina 0,88 mg/dL", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Potássio", "text": "Potássio 4,2 mEq/L em exame ocupacional.", "source": "F3", "quote": "potássio 4,2 mEq/L", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "procedure", "label": "Eletrocardiograma ocupacional", "text": "Solicitado no exame ocupacional; resultado ainda não recebido.", "source": "F2", "quote": "Ainda não recebeu o eletrocardiograma solicitado no exame ocupacional.", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Sono fragmentado", "text": "Sono fragmentado nas semanas de troca de escala.", "source": "F4", "quote": "relata sono fragmentado nas semanas de troca de escala", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "sleep"}},
        {"kind": "socialHistory", "label": "Bebidas energéticas", "text": "Usa bebidas energéticas nos turnos longos; tenta substituí-las por água e lanches de casa, com recaídas em plantões cheios.", "source": "F2", "quote": "Está tentando substituir parte das bebidas energéticas por água e lanches preparados em casa", "date": "@F2", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "diet"}},
        {"kind": "socialHistory", "label": "Turnos alternados", "text": "Motorista de ônibus em turnos alternados.", "source": "F4", "quote": "Rafael trabalha em turnos alternados", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "other"}}
      ]
    }
    """#,
    // Marta Siqueira
    #"""
    {
      "overview": {"text": "Dermatite irritativa das mãos por poeira e produtos de limpeza, praticamente resolvida com luvas.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Bibliotecária aposentada; reorganizou por semanas a biblioteca particular da família e prepara conservas com a irmã.", "sources": ["F1", "F4", "F2"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Ressecamento, prurido e fissuras superficiais nas mãos após contato frequente com poeira e produtos de limpeza, sem sinais de infecção local ou lesões em outras áreas.", "sources": ["F4"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Prurido e fissuras diminuíram com luvas e cuidados de barreira, com piora ao lavar caixas antigas. Na última consulta, a pele estava praticamente íntegra, sem dor, secreção ou novas fissuras.", "sources": ["F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Usa luvas nas etapas de limpeza e dividiu a organização do acervo em períodos menores, o que reduziu o incômodo.", "sources": ["F3", "F2"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Manter as medidas preventivas e procurar reavaliação se as lesões retornarem; sem consulta programada.", "sources": ["F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Ressecamento e fissuras nas mãos", "text": "Pele ressecada com fissuras superficiais e prurido após contato com poeira e produtos de limpeza; praticamente íntegra na última consulta.", "source": "F4", "quote": "Exame mostra pele ressecada e fissuras superficiais em alguns dedos, sem sinais de infecção local.", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "current", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Exposição a poeira e produtos de limpeza", "text": "Contato frequente com poeira e produtos de limpeza ao reorganizar livros; passou a usar luvas.", "source": "F4", "quote": "contato frequente com poeira e produtos de limpeza", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "exposure"}}
      ]
    }
    """#,
    // Otávio Lemos
    #"""
    {
      "overview": {"text": "Dificuldade para manter o sono ligada a prazos de trabalho, em melhora após mudanças de rotina.", "sources": ["F3", "F4", "F5"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Fotógrafo; o problema começou durante a montagem de uma exposição importante e ele teme recaída ao aceitar novos trabalhos.", "sources": ["F1", "F5", "F3"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Despertares de madrugada pensando em prazos e edição de imagens, com cansaço diurno. Nega humor persistentemente deprimido, pensamentos de autoagressão e uso de outras substâncias para dormir.", "sources": ["F5"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Com o computador fora do quarto e menos café após o almoço, passou a despertar em duas noites por semana, sobretudo com mensagens de clientes. Após a abertura da exposição, teve sono mais contínuo em cinco das últimas sete noites.", "sources": ["F4", "F3"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Reduziu a cafeína no fim do dia, silencia notificações profissionais após o horário combinado e voltou a caminhar pela manhã com o vizinho.", "sources": ["F4", "F3"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Preservar limites de horário e caminhar quando a agenda permitir; revisar a manutenção da rotina no retorno.", "sources": ["F3"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Dificuldade para manter o sono", "text": "Despertares de madrugada ligados a prazos de trabalho, com cansaço diurno; em melhora após medidas de rotina.", "source": "F5", "quote": "dificuldade para manter o sono desde o início de uma exposição importante", "date": "@F5", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "current", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Café", "text": "Usava café até o fim da tarde; reduziu o consumo após o almoço.", "source": "F4", "quote": "reduziu o café após o almoço", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "diet"}},
        {"kind": "socialHistory", "label": "Caminhada matinal", "text": "Voltou a caminhar pela manhã com o vizinho.", "source": "F3", "quote": "Voltou a caminhar pela manhã com o vizinho", "date": "@F3", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "activity"}},
        {"kind": "socialHistory", "label": "Outras substâncias para dormir", "text": "Nega uso de outras substâncias para dormir.", "source": "F5", "quote": "Nega uso de outras substâncias para dormir", "date": "@F5", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "substances"}}
      ]
    }
    """#,
    // Beatriz Campos
    #"""
    {
      "overview": {"text": "Sintomas nasais e oculares ligados a pó nas vistorias, controlados com proteção respiratória ajustada.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Engenheira ambiental que acompanha vistorias em estação de tratamento, em área com muito pó.", "sources": ["F1", "F4"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Congestão nasal, espirros e coceira ocular durante vistorias, com melhora nos fins de semana em casa. Mucosa nasal irritada, sem secreção purulenta; sem falta de ar, chiado ou febre.", "sources": ["F4"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Com proteção respiratória durante toda a vistoria, os espirros diminuíram claramente; houve uma crise em dia de vento quando o equipamento não foi usado desde o início. Na última consulta, apenas coceira ocular leve em vistoria longa.", "sources": ["F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "A empresa forneceu um modelo de proteção que se adapta melhor ao rosto.", "sources": ["F2"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Manter o equipamento desde a chegada ao local, registrar recorrências e retornar conforme necessidade após o período mais seco.", "sources": ["F3", "F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Congestão nasal e espirros relacionados ao trabalho", "text": "Congestão nasal, espirros e coceira ocular em vistorias com muito pó; controlados com proteção respiratória.", "source": "F4", "quote": "Beatriz relata nariz entupido, espirros e coceira ocular ao acompanhar vistorias em área com muito pó.", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Exposição ocupacional a pó", "text": "Vistorias em estação de tratamento com muito pó; usa proteção respiratória.", "source": "F4", "quote": "visitas a uma estação de tratamento", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "exposure"}}
      ]
    }
    """#,
    // Samuel Freitas
    #"""
    {
      "overview": {"text": "Lombalgia mecânica recorrente ligada à carga na marcenaria, em melhora com fisioterapia e ajuda.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Marceneiro, trabalha com peças grandes e planeja reorganizar a oficina para deixar materiais pesados mais acessíveis.", "sources": ["F1", "F4", "F2"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Dor lombar após vários dias carregando placas de madeira, sem trauma direto, com episódio semelhante há quatro anos. Sem febre, perda de força, dormência em sela, alteração urinária ou irradiação persistente.", "sources": ["F4"]}]},
        {"topic": "medications", "paragraphs": [{"text": "Usa paracetamol apenas em dias de maior incômodo, sem frequência fixa; usou em quatro dias em duas semanas e não usou analgésico na última semana. Nega outros medicamentos contínuos.", "sources": ["F4", "F3", "F2"]}]},
        {"topic": "examination", "paragraphs": [{"text": "Flexão lombar limitada pela dor a cerca de 60 graus na primeira consulta e cerca de 75 graus no retorno, com marcha e força preservadas.", "sources": ["F4", "F3"]}]},
        {"topic": "symptoms", "paragraphs": [{"text": "Melhora parcial com seis sessões de fisioterapia e carrinho para as peças; ainda piorava ao trabalhar sozinho. Na última consulta, concluiu uma encomenda sem crise forte, dorme melhor e não refere irradiação.", "sources": ["F3", "F2"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Manter exercícios orientados e adaptações de trabalho, com ajuda para cargas maiores. O segundo carrinho ainda não foi comprado; reavaliar após a reorganização da oficina.", "sources": ["F3", "F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Dor lombar", "text": "Dor lombar mecânica após carregar placas de madeira, com episódio semelhante há quatro anos; sem sinais de alarme. Em melhora com fisioterapia e adaptações.", "source": "F4", "quote": "Samuel relata dor lombar de início após vários dias carregando placas de madeira, sem queda ou trauma direto.", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "medication", "label": "Paracetamol", "text": "Uso relatado sob demanda, em dias de maior incômodo; sem uso na última semana de acompanhamento.", "source": "F4", "quote": "Usa paracetamol apenas em dias de maior incômodo, sem frequência fixa", "date": "", "clinicalStatus": "active", "certainty": "unknown", "medicationUse": "reported", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "apenas em dias de maior incômodo, sem frequência fixa", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "procedure", "label": "Fisioterapia", "text": "Seis sessões de fisioterapia com melhora parcial; faltou a duas sessões.", "source": "F3", "quote": "Refere melhora parcial com seis sessões de fisioterapia", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "socialHistory", "label": "Carga física na marcenaria", "text": "Transporta peças pesadas na oficina; passou a usar carrinho e dividir a carga com um ajudante.", "source": "F2", "quote": "conseguiu concluir uma encomenda menor sem crise forte ao dividir a carga com um ajudante", "date": "@F2", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": "exposure"}}
      ]
    }
    """#,
    // Nina Azevedo
    #"""
    {
      "overview": {"text": "Lesões inflamatórias na face ligadas a estresse e maquiagem, em melhora com rotina simples.", "sources": ["F3", "F4", "F5"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Designer de interiores, com visitas externas e apresentações para clientes que coincidem com as crises.", "sources": ["F1", "F5", "F4"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Pápulas e inflamação na região do queixo e mandíbula, sobretudo em semanas de maior ansiedade e quando dorme com maquiagem. Sem nódulos profundos ou sinais de infecção extensa.", "sources": ["F5"]}]},
        {"topic": "allergies", "paragraphs": [{"text": "Suspendeu por conta própria um produto com ácidos após ardor e descamação. Nega reação medicamentosa conhecida.", "sources": ["F5"]}]},
        {"topic": "medications", "paragraphs": [{"text": "Usa gel de limpeza e hidratante sem fragrância comprados por conta própria, na maior parte dos dias.", "sources": ["F5", "F4"]}]},
        {"topic": "examination", "paragraphs": [{"text": "Contagem de lesões em queda: 11 pápulas e três pústulas na primeira consulta, cinco pápulas e uma pústula no retorno, e duas pápulas pequenas com marcas residuais na última consulta.", "sources": ["F5", "F4", "F3"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Retira a maquiagem ao chegar em casa, parou de alternar produtos e leva lenços e itens de limpeza nos dias de visita. Teve piora ao voltar a usar a base antiga por dois dias.", "sources": ["F4", "F3"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Manter a rotina atual e reavaliar se houver nova piora; prefere não testar produtos adicionais por enquanto.", "sources": ["F3"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Pápulas e pústulas na face", "text": "Lesões inflamatórias no queixo e mandíbula, ligadas a ansiedade e a dormir com maquiagem; em melhora com rotina simples.", "source": "F5", "quote": "Exame mostra 11 pápulas e três pústulas pequenas na região mandibular, sem nódulos profundos ou sinais de infecção extensa.", "date": "@F5", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "allergy", "label": "Produto com ácidos", "text": "Ardor e descamação com produto cosmético com ácidos, suspenso; não caracterizado como alergia.", "source": "F5", "quote": "diz ter suspendido um produto com ácidos após ardor e descamação", "date": "@F5", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}}
      ]
    }
    """#,
    // Dora Valença
    #"""
    {
      "overview": {"text": "Edema maleolar ligado a longas horas em pé; conciliação de medicamentos ainda incompleta.", "sources": ["F2", "F3", "F4"]},
      "sections": [
        {"topic": "person", "paragraphs": [{"text": "Florista que trabalha em pé preparando arranjos em feiras; a filha ajuda a conferir os medicamentos.", "sources": ["F1", "F4", "F2"]}]},
        {"topic": "problems", "paragraphs": [{"text": "Hipertensão acompanhada em outro serviço. Edema maleolar discreto bilateral ao fim de feiras longas, que melhora pela manhã, com pele íntegra, pulsos presentes e sem falta de ar ou dor no peito.", "sources": ["F4"]}]},
        {"topic": "medications", "paragraphs": [{"text": "Usa losartana pela manhã, dose não informada; separa os comprimidos em uma caixa sem rótulo. Uma lista antiga traz um segundo comprimido para circulação que pode ter sido suspenso.", "sources": ["F4", "F3"]}]},
        {"topic": "results", "paragraphs": [{"text": "Exames de outro serviço, de dois meses antes do retorno: creatinina 0,79 mg/dL, sódio 140 mEq/L e potássio 4,4 mEq/L.", "sources": ["F3"]}]},
        {"topic": "examination", "paragraphs": [{"text": "Pressão de 132/78, 128/76 e 130/78 mmHg nas três consultas; peso de 62,1, 61,8 e 61,9 kg. Edema maleolar mínimo bilateral no fim do dia na última consulta.", "sources": ["F4", "F3", "F2"]}]},
        {"topic": "lifestyle", "paragraphs": [{"text": "Usa um banco alto entre os atendimentos e encerra a feira mais cedo duas vezes por semana, com menos inchaço.", "sources": ["F3"]}]},
        {"topic": "plan", "paragraphs": [{"text": "Continuar as adaptações no trabalho e concluir a conciliação dos medicamentos com o serviço que acompanha a pressão, trazendo a lista atualizada.", "sources": ["F2", "F3"]}]},
        {"topic": "conflicts", "paragraphs": [{"text": "Não está claro se o segundo comprimido segue em uso: Dora diz que pode ter sido suspenso, a filha acredita que ela ainda o toma, e uma receita recente traz apenas losartana.", "sources": ["F3", "F2"]}]}
      ],
      "facts": [
        {"kind": "problem", "label": "Hipertensão", "text": "Hipertensão acompanhada em outro serviço; pressão entre 128/76 e 132/78 mmHg nas consultas.", "source": "F4", "quote": "Tem hipertensão acompanhada em outro serviço", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "problem", "label": "Edema maleolar bilateral", "text": "Edema discreto nos tornozelos ao fim de feiras longas, que melhora pela manhã e com pausas sentada.", "source": "F4", "quote": "Exame mostra edema maleolar discreto bilateral ao fim da tarde, pele íntegra e pulsos presentes.", "date": "@F4", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "recurrent", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "medication", "label": "Losartana", "text": "Uso relatado pela manhã; dose não informada.", "source": "F4", "quote": "diz usar losartana pela manhã; não soube informar a dose", "date": "", "clinicalStatus": "active", "certainty": "unknown", "medicationUse": "reported", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "pela manhã", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "medication", "label": "Comprimido para circulação", "text": "Segundo comprimido de uma lista antiga, sem nome identificado; uso atual incerto.", "source": "F3", "quote": "um segundo comprimido “para circulação”, mas diz que o segundo pode ter sido suspenso há meses", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "reported", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "measurement", "label": "Peso", "text": "Peso 62,1 kg.", "source": "F4", "quote": "peso de 62,1 kg", "date": "@F4", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "weight", "value": "62.1", "unit": "kg", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "measurement", "label": "Peso", "text": "Peso 61,8 kg.", "source": "F3", "quote": "peso de 61,8 kg", "date": "@F3", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "weight", "value": "61.8", "unit": "kg", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "measurement", "label": "Peso", "text": "Peso 61,9 kg.", "source": "F2", "quote": "peso de 61,9 kg", "date": "@F2", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "weight", "value": "61.9", "unit": "kg", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Creatinina", "text": "Creatinina 0,79 mg/dL em exame de outro serviço.", "source": "F3", "quote": "creatinina 0,79 mg/dL", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Sódio", "text": "Sódio 140 mEq/L em exame de outro serviço.", "source": "F3", "quote": "sódio 140 mEq/L", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}},
        {"kind": "result", "label": "Potássio", "text": "Potássio 4,4 mEq/L em exame de outro serviço.", "source": "F3", "quote": "potássio 4,4 mEq/L", "date": "", "clinicalStatus": "unknown", "certainty": "unknown", "medicationUse": "unknown", "dosage": "", "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown", "ips": {"course": "unknown", "frequency": "", "route": "", "eventStatus": "completed", "nextDate": "", "socialDomain": ""}}
      ]
    }
    """#,
  ]
}
