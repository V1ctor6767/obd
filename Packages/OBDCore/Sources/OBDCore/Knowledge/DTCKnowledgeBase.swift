import Foundation

public enum Severity: Int, Codable, Sendable, Comparable, CaseIterable {
    case info = 0, low, moderate, high, critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .info: return "Informativo"
        case .low: return "Baixa"
        case .moderate: return "Moderada"
        case .high: return "Alta"
        case .critical: return "Crítica"
        }
    }
}

/// Informação sobre um código de falha, separada em três níveis de confiança:
///
/// 1. `standardDescription` — descrição padronizada do código (SAE J2012 / ISO 15031-6);
/// 2. `vehicleNote` — observação específica do veículo cadastrado, quando houver;
/// 3. `possibleCauses` / `checks` — hipóteses de diagnóstico, nunca uma conclusão.
public struct DTCInfo: Sendable, Equatable {
    public let code: String
    /// `nil` quando o código não consta na base (ex.: códigos definidos pelo fabricante).
    public let standardDescription: String?
    public let isManufacturerSpecific: Bool
    public let system: String
    /// Gravidade estimada, genérica. `nil` quando não há base para estimar.
    public let severity: Severity?
    public let possibleCauses: [String]
    public let components: [String]
    public let checks: [String]
    public let vehicleNote: String?
}

public enum DTCKnowledgeBase {

    struct Entry {
        let description: String
        let system: String
        let severity: Severity
        let causes: [String]
        let components: [String]
        let checks: [String]
    }

    public static func info(for dtc: DTC, vehicle: VehicleProfile? = nil) -> DTCInfo {
        let note = vehicle.flatMap { VehicleNotes.note(for: dtc, vehicle: $0) }
        if let entry = entries[dtc.code] {
            return DTCInfo(code: dtc.code, standardDescription: entry.description,
                           isManufacturerSpecific: false, system: entry.system, severity: entry.severity,
                           possibleCauses: entry.causes, components: entry.components,
                           checks: entry.checks, vehicleNote: note)
        }
        return DTCInfo(code: dtc.code, standardDescription: nil,
                       isManufacturerSpecific: dtc.isManufacturerSpecific,
                       system: genericSystem(for: dtc), severity: nil,
                       possibleCauses: [], components: [],
                       checks: dtc.isManufacturerSpecific
                           ? ["Código definido pelo fabricante: a descrição correta depende da documentação de serviço da montadora para este veículo e esta central.",
                              "Anote o código e as condições em que surgiu antes de apagar qualquer falha."]
                           : ["Código padronizado ainda não incluído na base do aplicativo. Consulte a tabela SAE J2012."],
                       vehicleNote: note)
    }

    static func genericSystem(for dtc: DTC) -> String {
        let chars = Array(dtc.code)
        guard chars.count == 5 else { return "Não identificado" }
        switch chars[0] {
        case "C": return "Chassi"
        case "B": return "Carroceria"
        case "U": return "Rede de comunicação entre módulos"
        default: break
        }
        switch chars[2] {
        case "0", "1", "2": return "Medição de ar e combustível"
        case "3": return "Sistema de ignição / falhas de combustão"
        case "4": return "Controle auxiliar de emissões"
        case "5": return "Velocidade do veículo e marcha lenta"
        case "6": return "Central eletrônica e circuitos de saída"
        case "7", "8", "9": return "Transmissão"
        default: return "Motor / transmissão"
        }
    }

    // MARK: - Verificações recorrentes

    private static let wiring = "Inspecionar chicote e conector do componente (oxidação, pinos frouxos, fios rompidos ou em curto)."
    private static let supply = "Medir alimentação (referência de 5 V quando aplicável) e massa no conector com multímetro."
    private static let compare = "Comparar a leitura do sensor em tempo real com um valor de referência plausível."

    private static func sensorCircuit(_ code: String, _ description: String, system: String, sensor: String,
                                      severity: Severity = .moderate, extraCauses: [String] = [],
                                      extraChecks: [String] = []) -> (String, Entry) {
        let capitalized: String = sensor.prefix(1).uppercased() + String(sensor.dropFirst())
        let causes: [String] = ["Falha no circuito elétrico do \(sensor) (fio rompido, curto ou mau contato)",
                                "\(capitalized) com defeito"] + extraCauses
        let components: [String] = [capitalized, "Chicote e conector do sensor", "Central eletrônica (menos provável)"]
        let checks: [String] = [wiring, supply, compare] + extraChecks
        return (code, Entry(description: description, system: system, severity: severity,
                            causes: causes, components: components, checks: checks))
    }

    static let entries: [String: Entry] = {
        var list: [(String, Entry)] = []

        // MAP
        let mapSystem = "Medição de ar — sensor de pressão do coletor (MAP)"
        list.append(sensorCircuit("P0105", "Circuito do sensor de pressão absoluta do coletor / pressão barométrica", system: mapSystem, sensor: "sensor MAP"))
        list.append(sensorCircuit("P0106", "Sensor de pressão do coletor / barométrica — faixa ou desempenho", system: mapSystem, sensor: "sensor MAP",
                                  extraCauses: ["Entrada falsa de ar no coletor", "Mangueira ou tomada de vácuo do sensor obstruída ou solta"],
                                  extraChecks: ["Com a ignição ligada e o motor parado, o MAP deve ficar próximo da pressão atmosférica local."]))
        list.append(sensorCircuit("P0107", "Circuito do sensor de pressão do coletor / barométrica — sinal baixo", system: mapSystem, sensor: "sensor MAP"))
        list.append(sensorCircuit("P0108", "Circuito do sensor de pressão do coletor / barométrica — sinal alto", system: mapSystem, sensor: "sensor MAP"))

        // IAT
        let iatSystem = "Medição de ar — sensor de temperatura do ar de admissão"
        list.append(sensorCircuit("P0110", "Circuito do sensor de temperatura do ar de admissão", system: iatSystem, sensor: "sensor de temperatura do ar", severity: .low))
        list.append(sensorCircuit("P0112", "Circuito do sensor de temperatura do ar de admissão — sinal baixo", system: iatSystem, sensor: "sensor de temperatura do ar", severity: .low))
        list.append(sensorCircuit("P0113", "Circuito do sensor de temperatura do ar de admissão — sinal alto", system: iatSystem, sensor: "sensor de temperatura do ar", severity: .low))

        // ECT
        let ectSystem = "Arrefecimento — sensor de temperatura do motor"
        list.append(sensorCircuit("P0115", "Circuito do sensor de temperatura do líquido de arrefecimento", system: ectSystem, sensor: "sensor de temperatura do motor"))
        list.append(sensorCircuit("P0116", "Sensor de temperatura do líquido de arrefecimento — faixa ou desempenho", system: ectSystem, sensor: "sensor de temperatura do motor",
                                  extraCauses: ["Nível baixo do líquido de arrefecimento", "Válvula termostática com funcionamento irregular"]))
        list.append(sensorCircuit("P0117", "Circuito do sensor de temperatura do líquido de arrefecimento — sinal baixo", system: ectSystem, sensor: "sensor de temperatura do motor"))
        list.append(sensorCircuit("P0118", "Circuito do sensor de temperatura do líquido de arrefecimento — sinal alto", system: ectSystem, sensor: "sensor de temperatura do motor"))
        list.append(("P0125", Entry(description: "Temperatura do líquido de arrefecimento insuficiente para controle em malha fechada",
                                    system: ectSystem, severity: .low,
                                    causes: ["Válvula termostática travada aberta", "Sensor de temperatura com leitura abaixo da real", "Nível baixo do líquido de arrefecimento"],
                                    components: ["Válvula termostática", "Sensor de temperatura do motor"],
                                    checks: ["Acompanhar a curva de aquecimento do motor no painel de sensores.", "Verificar nível e estado do líquido de arrefecimento com o motor frio."])))
        list.append(("P0128", Entry(description: "Termostato — temperatura do líquido de arrefecimento abaixo da temperatura de regulagem",
                                    system: "Arrefecimento", severity: .low,
                                    causes: ["Válvula termostática travada aberta", "Sensor de temperatura com leitura abaixo da real"],
                                    components: ["Válvula termostática", "Sensor de temperatura do motor"],
                                    checks: ["Acompanhar o tempo que o motor leva para atingir a temperatura de trabalho.", compare])))

        // TPS
        let tpsSystem = "Medição de ar — sensor de posição da borboleta"
        list.append(sensorCircuit("P0120", "Circuito do sensor de posição da borboleta / pedal A", system: tpsSystem, sensor: "sensor de posição da borboleta"))
        list.append(sensorCircuit("P0121", "Sensor de posição da borboleta / pedal A — faixa ou desempenho", system: tpsSystem, sensor: "sensor de posição da borboleta",
                                  extraChecks: ["Com a ignição ligada e o motor parado, abrir a borboleta lentamente: a leitura deve subir de forma contínua, sem saltos."]))
        list.append(sensorCircuit("P0122", "Circuito do sensor de posição da borboleta / pedal A — sinal baixo", system: tpsSystem, sensor: "sensor de posição da borboleta"))
        list.append(sensorCircuit("P0123", "Circuito do sensor de posição da borboleta / pedal A — sinal alto", system: tpsSystem, sensor: "sensor de posição da borboleta"))

        // Sondas lambda
        let o2System = "Controle de mistura — sonda lambda"
        let o2Checks = [wiring, "Observar a tensão da sonda em tempo real com o motor aquecido e em malha fechada.", "Verificar vazamentos no escapamento antes da sonda."]
        func o2(_ code: String, _ description: String, sensor: String, heater: Bool = false) {
            list.append((code, Entry(description: description, system: o2System, severity: .moderate,
                                     causes: heater
                                        ? ["Resistência de aquecimento da sonda aberta", "Fusível ou alimentação do aquecimento", "Falha no chicote do aquecimento"]
                                        : ["Sonda lambda envelhecida ou contaminada", "Falha no chicote ou conector da sonda", "Vazamento no escapamento antes da sonda", "Mistura realmente fora do ideal (a sonda pode estar apenas relatando o problema)"],
                                     components: [sensor, "Chicote e conector da sonda"] + (heater ? ["Fusível do circuito de aquecimento"] : []),
                                     checks: heater ? [wiring, "Medir a resistência do aquecimento da sonda e a alimentação no conector."] : o2Checks)))
        }
        o2("P0130", "Circuito da sonda lambda — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador")
        o2("P0131", "Circuito da sonda lambda — tensão baixa — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador")
        o2("P0132", "Circuito da sonda lambda — tensão alta — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador")
        o2("P0133", "Circuito da sonda lambda — resposta lenta — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador")
        o2("P0134", "Circuito da sonda lambda — sem atividade — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador")
        o2("P0135", "Circuito de aquecimento da sonda lambda — banco 1, sensor 1", sensor: "Sonda lambda pré-catalisador", heater: true)
        o2("P0136", "Circuito da sonda lambda — banco 1, sensor 2", sensor: "Sonda lambda pós-catalisador")
        o2("P0137", "Circuito da sonda lambda — tensão baixa — banco 1, sensor 2", sensor: "Sonda lambda pós-catalisador")
        o2("P0138", "Circuito da sonda lambda — tensão alta — banco 1, sensor 2", sensor: "Sonda lambda pós-catalisador")
        o2("P0140", "Circuito da sonda lambda — sem atividade — banco 1, sensor 2", sensor: "Sonda lambda pós-catalisador")
        o2("P0141", "Circuito de aquecimento da sonda lambda — banco 1, sensor 2", sensor: "Sonda lambda pós-catalisador", heater: true)

        // Mistura
        let mixSystem = "Controle de mistura ar/combustível"
        list.append(("P0171", Entry(description: "Sistema muito pobre — banco 1", system: mixSystem, severity: .moderate,
                                    causes: ["Entrada falsa de ar após a borboleta", "Pressão ou vazão de combustível insuficiente (bomba, filtro, regulador)", "Bicos injetores parcialmente obstruídos", "Leitura incorreta do sensor de carga (MAP/MAF)", "Vazamento no escapamento antes da sonda"],
                                    components: ["Mangueiras de vácuo e juntas do coletor", "Bomba e filtro de combustível", "Bicos injetores", "Sensor MAP/MAF", "Sonda lambda"],
                                    checks: ["Observar STFT e LTFT em marcha lenta e a cerca de 2500 rpm: correção alta só em marcha lenta sugere entrada falsa de ar; alta em toda a faixa sugere alimentação de combustível.", "Medir a pressão de combustível com manômetro.", "Inspecionar mangueiras de vácuo e a junta do coletor."])))
        list.append(("P0172", Entry(description: "Sistema muito rico — banco 1", system: mixSystem, severity: .moderate,
                                    causes: ["Pressão de combustível acima do especificado", "Bico injetor com vazamento", "Leitura incorreta do sensor de carga (MAP/MAF) ou de temperatura", "Válvula do cânister (purga) aberta", "Filtro de ar muito obstruído"],
                                    components: ["Regulador de pressão", "Bicos injetores", "Sensor MAP/MAF", "Sensor de temperatura do motor", "Válvula de purga do cânister"],
                                    checks: ["Observar STFT e LTFT com o motor aquecido.", "Conferir a leitura de temperatura do motor: um sensor indicando motor frio enriquece a mistura.", "Medir a pressão de combustível com manômetro."])))

        // Injetores
        for cylinder in 1...4 {
            list.append(("P020\(cylinder)", Entry(description: "Circuito do injetor — cilindro \(cylinder)", system: "Injeção de combustível", severity: .high,
                                                 causes: ["Bobina do bico injetor aberta ou em curto", "Falha no chicote ou conector do injetor", "Falha no acionamento pela central (menos provável)"],
                                                 components: ["Bico injetor do cilindro \(cylinder)", "Chicote dos injetores"],
                                                 checks: [wiring, "Medir a resistência do bico e comparar com a dos demais cilindros.", "Verificar o pulso de acionamento com lâmpada de teste apropriada (noid light) ou osciloscópio."])))
        }

        // Falhas de combustão
        let misfireCauses = ["Velas desgastadas ou com folga incorreta", "Cabos de vela ou bobina com fuga", "Bico injetor obstruído ou com falha elétrica", "Entrada falsa de ar", "Baixa compressão no cilindro", "Combustível de má qualidade"]
        let misfireChecks = ["Inspecionar velas, cabos e bobina.", "Trocar velas ou cabos de posição entre cilindros e observar se a falha acompanha a peça.", "Medir a compressão dos cilindros se a parte elétrica e a injeção estiverem em ordem."]
        list.append(("P0300", Entry(description: "Falhas de combustão aleatórias ou em vários cilindros", system: "Ignição / falhas de combustão", severity: .high,
                                    causes: misfireCauses, components: ["Velas", "Cabos de vela", "Bobina de ignição", "Bicos injetores"],
                                    checks: misfireChecks + ["Falha de combustão contínua pode superaquecer e danificar o catalisador: evite rodar com o motor falhando."])))
        for cylinder in 1...4 {
            list.append(("P030\(cylinder)", Entry(description: "Falha de combustão detectada — cilindro \(cylinder)", system: "Ignição / falhas de combustão", severity: .high,
                                                 causes: misfireCauses, components: ["Vela do cilindro \(cylinder)", "Cabo de vela / bobina", "Bico injetor do cilindro \(cylinder)"],
                                                 checks: misfireChecks)))
        }

        list.append(sensorCircuit("P0325", "Circuito do sensor de detonação 1 — banco 1", system: "Ignição — sensor de detonação", sensor: "sensor de detonação",
                                  extraCauses: ["Sensor com aperto incorreto no bloco"]))
        list.append(sensorCircuit("P0335", "Circuito do sensor de posição do virabrequim A", system: "Ignição — sensor de rotação", sensor: "sensor de rotação", severity: .high,
                                  extraCauses: ["Roda fônica danificada ou com sujeira metálica", "Folga incorreta entre sensor e roda fônica"]))
        list.append(sensorCircuit("P0336", "Sensor de posição do virabrequim A — faixa ou desempenho", system: "Ignição — sensor de rotação", sensor: "sensor de rotação", severity: .high,
                                  extraCauses: ["Roda fônica danificada ou com sujeira metálica"]))
        list.append(sensorCircuit("P0340", "Circuito do sensor de posição do comando de válvulas A — banco 1", system: "Ignição — sensor de fase", sensor: "sensor de fase"))
        list.append(("P0351", Entry(description: "Circuito primário/secundário da bobina de ignição A", system: "Ignição", severity: .high,
                                    causes: ["Bobina de ignição com defeito", "Falha no chicote ou conector da bobina", "Falha no acionamento pela central (menos provável)"],
                                    components: ["Bobina de ignição", "Chicote da bobina"], checks: [wiring, "Medir alimentação e resistências da bobina."])))
        list.append(("P0352", Entry(description: "Circuito primário/secundário da bobina de ignição B", system: "Ignição", severity: .high,
                                    causes: ["Bobina de ignição com defeito", "Falha no chicote ou conector da bobina", "Falha no acionamento pela central (menos provável)"],
                                    components: ["Bobina de ignição", "Chicote da bobina"], checks: [wiring, "Medir alimentação e resistências da bobina."])))

        // Emissões
        list.append(("P0420", Entry(description: "Eficiência do catalisador abaixo do limite — banco 1", system: "Controle de emissões — catalisador", severity: .moderate,
                                    causes: ["Catalisador com eficiência reduzida", "Sonda pós-catalisador com leitura incorreta", "Vazamento no escapamento", "Falhas de combustão ou mistura incorreta que danificaram o catalisador"],
                                    components: ["Catalisador", "Sonda lambda pós-catalisador", "Escapamento"],
                                    checks: ["Resolver primeiro qualquer código de mistura ou de falha de combustão.", "Comparar o sinal da sonda pós-catalisador com o da pré: a pós deve oscilar bem menos.", "Verificar vazamentos no escapamento."])))
        list.append(("P0443", Entry(description: "Circuito da válvula de purga do sistema evaporativo (cânister)", system: "Controle de emissões — sistema evaporativo", severity: .low,
                                    causes: ["Válvula de purga com bobina aberta ou em curto", "Falha no chicote ou conector da válvula"],
                                    components: ["Válvula de purga do cânister", "Chicote da válvula"], checks: [wiring, "Medir a resistência da válvula de purga."])))

        // Arrefecimento, velocidade, marcha lenta
        list.append(("P0480", Entry(description: "Circuito de controle do eletroventilador 1", system: "Arrefecimento — eletroventilador", severity: .high,
                                    causes: ["Relé do eletroventilador com defeito", "Fusível queimado", "Falha no chicote", "Motor do eletroventilador com defeito"],
                                    components: ["Relé e fusível do eletroventilador", "Eletroventilador", "Chicote"],
                                    checks: ["Verificar fusível e relé.", "Acompanhar a temperatura do motor: sem eletroventilador o motor pode superaquecer em trânsito lento."])))
        // Sensor de nível de combustível (boia do tanque)
        for (code, description) in [("P0460", "Circuito do sensor de nível de combustível"),
                                    ("P0461", "Sensor de nível de combustível — faixa ou desempenho"),
                                    ("P0462", "Circuito do sensor de nível de combustível — sinal baixo"),
                                    ("P0463", "Circuito do sensor de nível de combustível — sinal alto"),
                                    ("P0464", "Circuito do sensor de nível de combustível — sinal intermitente")] {
            list.append((code, Entry(description: description, system: "Combustível — sensor de nível (boia do tanque)", severity: .low,
                                     causes: ["Boia do tanque com trilha resistiva gasta ou travada", "Fio de sinal ou massa do sensor rompido, em curto ou com mau contato",
                                              "Conector da bomba/boia oxidado", "Falha no circuito do marcador no painel"],
                                     components: ["Sensor de nível (boia), integrado ao conjunto da bomba de combustível", "Chicote e conector do tanque", "Marcador de combustível no painel"],
                                     checks: ["Comparar o nível lido em tempo real (PID 2F), quando a ECU o fornece, com o marcador do painel e com a quantidade real no tanque.",
                                              wiring,
                                              "Medir a resistência da boia e verificar se varia de forma contínua com o nível."])))
        }

        // Eletroventiladores (circuitos de controle)
        for (code, fan, level) in [("P0691", 1, "baixo"), ("P0692", 1, "alto"), ("P0693", 2, "baixo"),
                                   ("P0694", 2, "alto"), ("P0695", 3, "baixo"), ("P0696", 3, "alto")] {
            list.append((code, Entry(description: "Circuito de controle do eletroventilador \(fan) — sinal \(level)",
                                     system: "Arrefecimento — eletroventilador", severity: .moderate,
                                     causes: ["Relé do eletroventilador com defeito ou ausente", "Fusível queimado", "Fio do comando do relé rompido ou em curto",
                                              "Estágio do eletroventilador que não existe nesta versão do veículo (a central pode acusar o circuito mesmo assim)"],
                                     components: ["Relé e fusível do eletroventilador", "Chicote de comando do relé", "Eletroventilador"],
                                     checks: ["Verificar fusíveis e relés do eletroventilador.", wiring,
                                              "Acompanhar a temperatura do motor e observar se o eletroventilador liga quando ela sobe.",
                                              "Confirmar quantos estágios/velocidades de eletroventilador esta versão do veículo possui."])))
        }

        // Ar-condicionado — sensor de pressão do fluido refrigerante
        for (code, description) in [("P0530", "Circuito do sensor de pressão do fluido refrigerante do ar-condicionado A"),
                                    ("P0531", "Sensor de pressão do fluido refrigerante do ar-condicionado A — faixa ou desempenho"),
                                    ("P0532", "Circuito do sensor de pressão do fluido refrigerante do ar-condicionado A — sinal baixo"),
                                    ("P0533", "Circuito do sensor de pressão do fluido refrigerante do ar-condicionado A — sinal alto")] {
            list.append((code, Entry(description: description, system: "Ar-condicionado — sensor de pressão", severity: .low,
                                     causes: ["Sensor de pressão do ar-condicionado desconectado ou com defeito", "Fio de sinal ou de referência rompido ou em curto",
                                              "Carga de fluido refrigerante fora do normal",
                                              "Veículo sem ar-condicionado: a central pode acusar o circuito de um sensor que não está instalado"],
                                     components: ["Sensor de pressão do ar-condicionado", "Chicote e conector do sensor"],
                                     checks: ["Confirmar se o veículo tem ar-condicionado e se o sensor de pressão existe e está conectado.", wiring, supply])))
        }

        list.append(sensorCircuit("P0500", "Sensor de velocidade do veículo A", system: "Velocidade do veículo", sensor: "sensor de velocidade",
                                  extraChecks: ["Comparar a velocidade lida pela ECU com a do velocímetro com o veículo em movimento."]))
        let idleCauses = ["Atuador de marcha lenta sujo ou com defeito", "Corpo de borboleta sujo", "Entrada falsa de ar", "Falha no chicote do atuador"]
        let idleChecks = ["Limpar e inspecionar o corpo de borboleta e o atuador de marcha lenta.", "Procurar entradas falsas de ar.", "Observar a rotação e as correções de combustível em marcha lenta com o motor aquecido."]
        for (code, description) in [("P0505", "Sistema de controle da marcha lenta"),
                                    ("P0506", "Sistema de controle da marcha lenta — rotação abaixo do esperado"),
                                    ("P0507", "Sistema de controle da marcha lenta — rotação acima do esperado")] {
            list.append((code, Entry(description: description, system: "Marcha lenta", severity: .moderate, causes: idleCauses,
                                     components: ["Atuador de marcha lenta", "Corpo de borboleta", "Mangueiras de vácuo"], checks: idleChecks)))
        }

        // Tensão e central
        let voltageChecks = ["Medir a tensão da bateria com o motor desligado e em funcionamento.", "Inspecionar terminais da bateria e pontos de massa.", "Testar o alternador."]
        for (code, description) in [("P0560", "Tensão do sistema"), ("P0562", "Tensão do sistema baixa"), ("P0563", "Tensão do sistema alta")] {
            list.append((code, Entry(description: description, system: "Sistema elétrico", severity: .moderate,
                                     causes: ["Bateria fraca ou em fim de vida", "Alternador ou regulador de tensão com defeito", "Mau contato em terminais ou pontos de massa"],
                                     components: ["Bateria", "Alternador / regulador de tensão", "Cabos e pontos de massa"], checks: voltageChecks)))
        }
        for (code, description) in [("P0601", "Módulo de controle — erro de verificação da memória"),
                                    ("P0602", "Módulo de controle — erro de programação"),
                                    ("P0606", "Módulo de controle — falha no processador")] {
            list.append((code, Entry(description: description, system: "Central eletrônica", severity: .high,
                                     causes: ["Falha interna da central", "Alimentação ou massa da central instável", "Programação incompleta ou corrompida"],
                                     components: ["Central eletrônica (ECU)", "Alimentação e massas da central"],
                                     checks: ["Antes de suspeitar da central, conferir bateria, alimentações e pontos de massa.", "Verificar se o código retorna após ser apagado."])))
        }
        list.append(("P0650", Entry(description: "Circuito de controle da lâmpada indicadora de falha (MIL)", system: "Central eletrônica e circuitos de saída", severity: .low,
                                    causes: ["Lâmpada queimada", "Falha no chicote entre a central e o painel"],
                                    components: ["Lâmpada de injeção no painel", "Chicote"], checks: ["Verificar se a lâmpada acende ao ligar a ignição.", wiring])))

        return Dictionary(list, uniquingKeysWith: { first, _ in first })
    }()
}

/// Observações específicas por veículo. Só entram aqui informações com fonte
/// confiável ou características gerais do tipo de veículo — nunca suposições
/// sobre a central de um modelo.
public enum VehicleNotes {
    public static func note(for dtc: DTC, vehicle: VehicleProfile) -> String? {
        guard vehicle.isFlexFuel else { return nil }
        switch dtc.code {
        case "P0171", "P0172":
            return "Veículo flex: depois de trocar de combustível (gasolina ↔ etanol), a central leva algum tempo de uso para reaprender a mistura, e as correções ficam altas nesse período. Considere se houve abastecimento recente com combustível diferente antes de procurar um defeito. (Característica geral de veículos flex; não é informação de manual da montadora.)"
        case "P0130", "P0131", "P0132", "P0133", "P0134":
            return "Veículo flex: a sonda lambda também é usada para identificar o combustível no tanque. Uma falha na sonda pode afetar o reconhecimento do combustível e a partida a frio. (Característica geral de veículos flex; não é informação de manual da montadora.)"
        default:
            return nil
        }
    }
}
