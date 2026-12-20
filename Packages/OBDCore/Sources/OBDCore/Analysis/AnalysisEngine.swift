import Foundation

public struct Sample: Sendable, Codable, Equatable {
    public let time: Date
    public let value: Double

    public init(time: Date, value: Double) {
        self.time = time
        self.value = value
    }
}

/// Tudo o que a análise pode usar. Só entram dados efetivamente lidos do veículo.
public struct AnalysisInput: Sendable {
    public var series: [UInt8: [Sample]]
    public var statuses: [UInt8: SensorStatus]
    public var supportedPIDs: Set<UInt8>
    /// `nil` = a leitura de falhas ainda não foi feita nesta sessão.
    public var confirmedDTCs: [DTC]?
    public var pendingDTCs: [DTC]?
    public var monitors: MonitorStatus?
    public var adapterVoltage: Double?
    public var vehicle: VehicleProfile?

    public init(series: [UInt8: [Sample]] = [:], statuses: [UInt8: SensorStatus] = [:],
                supportedPIDs: Set<UInt8> = [], confirmedDTCs: [DTC]? = nil, pendingDTCs: [DTC]? = nil,
                monitors: MonitorStatus? = nil, adapterVoltage: Double? = nil, vehicle: VehicleProfile? = nil) {
        self.series = series
        self.statuses = statuses
        self.supportedPIDs = supportedPIDs
        self.confirmedDTCs = confirmedDTCs
        self.pendingDTCs = pendingDTCs
        self.monitors = monitors
        self.adapterVoltage = adapterVoltage
        self.vehicle = vehicle
    }
}

/// Uma observação da análise. Sempre traz os dados que a sustentam e é redigida
/// como hipótese: o app não declara peça defeituosa.
public struct Finding: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let severity: Severity
    /// O que foi identificado.
    public let summary: String
    /// Parâmetros que sustentam a observação.
    public let evidence: [String]
    public let possibleCauses: [String]
    /// O que deve ser verificado.
    public let checks: [String]
    /// Próximo teste recomendado.
    public let nextTest: String

    public init(id: String, title: String, severity: Severity, summary: String, evidence: [String],
                possibleCauses: [String], checks: [String], nextTest: String) {
        self.id = id
        self.title = title
        self.severity = severity
        self.summary = summary
        self.evidence = evidence
        self.possibleCauses = possibleCauses
        self.checks = checks
        self.nextTest = nextTest
    }
}

public struct AnalysisReport: Sendable, Codable, Equatable {
    public let generatedAt: Date
    public let findings: [Finding]
    /// Avaliações que não puderam ser feitas, com o motivo.
    public let insufficientData: [String]
    public let sampleCount: Int

    public init(generatedAt: Date, findings: [Finding], insufficientData: [String], sampleCount: Int) {
        self.generatedAt = generatedAt
        self.findings = findings
        self.insufficientData = insufficientData
        self.sampleCount = sampleCount
    }
}

/// Regras de análise sobre os dados lidos. Os limites são genéricos (não são
/// especificações da montadora) e por isso toda observação é uma hipótese.
public struct AnalysisEngine: Sendable {

    public struct Thresholds: Sendable {
        public var overheatC = 108.0
        public var criticalOverheatC = 115.0
        public var warmEngineC = 70.0
        public var warmupSeconds = 900.0
        public var trimWarning = 10.0
        public var trimHigh = 20.0
        public var idleWindowSeconds = 30.0
        public var idleMinSamples = 15
        public var idleRangeRPM = 300.0
        public var idleStdDevRPM = 100.0
        public var idleMapHighKPa = 70.0
        public var chargingLowV = 13.0
        public var chargingHighV = 15.0
        public var restingLowV = 11.8
        public init() {}
    }

    public let thresholds: Thresholds

    public init(thresholds: Thresholds = Thresholds()) {
        self.thresholds = thresholds
    }

    public func analyze(_ input: AnalysisInput, now: Date = Date()) -> AnalysisReport {
        var context = Context(input: input, thresholds: thresholds)
        context.checkDTCs()
        context.checkCoolant()
        context.checkFuelTrims()
        context.checkIdle()
        context.checkVoltage()
        context.checkConsistency()
        context.checkSilentSensors()

        let total = input.series.values.reduce(0) { $0 + $1.count }
        if total < 10 {
            context.insufficient.insert("Poucas leituras de sensores nesta sessão (\(total)). Deixe o painel de sensores coletando dados por alguns minutos, com o motor em funcionamento, antes de analisar.", at: 0)
        }
        let ordered = context.findings.sorted { $0.severity > $1.severity }
        return AnalysisReport(generatedAt: now, findings: ordered,
                              insufficientData: context.insufficient, sampleCount: total)
    }
}

private struct Context {
    let input: AnalysisInput
    let thresholds: AnalysisEngine.Thresholds
    var findings: [Finding] = []
    var insufficient: [String] = []

    init(input: AnalysisInput, thresholds: AnalysisEngine.Thresholds) {
        self.input = input
        self.thresholds = thresholds
    }

    func values(_ pid: UInt8) -> [Sample] { input.series[pid] ?? [] }
    func latest(_ pid: UInt8) -> Double? { input.series[pid]?.last?.value }
    func supported(_ pid: UInt8) -> Bool { input.supportedPIDs.contains(pid) }
    func fmt(_ value: Double, _ digits: Int = 0) -> String { String(format: "%.\(digits)f", value) }

    func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
    func stdDev(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let average = mean(values)
        return (values.reduce(0) { $0 + ($1 - average) * ($1 - average) } / Double(values.count - 1)).squareRoot()
    }

    var engineRunning: Bool? {
        guard let rpm = latest(PID.rpm) else { return nil }
        return rpm > 400
    }

    func missing(_ pid: UInt8, _ what: String) -> String {
        supported(pid)
            ? "\(what): o sensor é suportado, mas ainda não há leituras nesta sessão."
            : "\(what): o veículo não fornece este dado pelo OBD2 genérico."
    }

    // MARK: - Falhas registradas

    mutating func checkDTCs() {
        guard let confirmed = input.confirmedDTCs else {
            insufficient.append("Falhas registradas: a leitura de códigos ainda não foi feita nesta sessão (aba Falhas).")
            return
        }
        let pending = input.pendingDTCs ?? []
        if let monitors = input.monitors, monitors.milOn, confirmed.isEmpty {
            findings.append(Finding(
                id: "mil-without-codes", title: "Luz de falha acesa sem códigos lidos", severity: .moderate,
                summary: "A ECU informa que a luz de injeção (MIL) está comandada, mas a leitura não trouxe códigos confirmados.",
                evidence: ["MIL: acesa (PID 01)", "Códigos confirmados lidos: 0", "Contagem informada pela ECU: \(monitors.dtcCount)"],
                possibleCauses: ["Leitura de códigos incompleta ou serviço não respondido pela ECU", "Códigos armazenados em formato que o OBD2 genérico não expõe"],
                checks: ["Repetir a leitura de falhas com a ignição ligada e o motor desligado."],
                nextTest: "Repetir a leitura; se persistir, usar um scanner com suporte ao protocolo da montadora."))
        }
        guard !confirmed.isEmpty || !pending.isEmpty else { return }

        var evidence: [String] = []
        var worst = Severity.low
        for dtc in confirmed {
            let info = DTCKnowledgeBase.info(for: dtc, vehicle: input.vehicle)
            evidence.append("\(dtc.code) (confirmado): \(info.standardDescription ?? "descrição não disponível na base")")
            worst = max(worst, info.severity ?? .moderate)
        }
        for dtc in pending {
            let info = DTCKnowledgeBase.info(for: dtc, vehicle: input.vehicle)
            evidence.append("\(dtc.code) (pendente): \(info.standardDescription ?? "descrição não disponível na base")")
        }
        if let monitors = input.monitors {
            evidence.append("Luz de falha (MIL): \(monitors.milOn ? "acesa" : "apagada")")
        }
        findings.append(Finding(
            id: "stored-dtcs", title: "Falhas registradas na ECU", severity: confirmed.isEmpty ? .low : worst,
            summary: "A ECU tem \(confirmed.count) código(s) confirmado(s) e \(pending.count) pendente(s).",
            evidence: evidence,
            possibleCauses: ["Um código indica o circuito ou a condição em que a ECU detectou algo fora do esperado — não identifica, sozinho, a peça com defeito."],
            checks: ["Abrir cada código na aba Falhas para ver causas possíveis e verificações.", "Consultar o quadro congelado (freeze frame), se disponível, para saber em que condição a falha ocorreu."],
            nextTest: "Seguir as verificações do código de maior gravidade antes de apagar qualquer falha."))
    }

    // MARK: - Temperatura do motor

    mutating func checkCoolant() {
        guard let temp = latest(PID.coolantTemp) else {
            insufficient.append(missing(PID.coolantTemp, "Temperatura do motor"))
            return
        }
        if temp <= -40 || temp >= 215 {
            findings.append(Finding(
                id: "coolant-implausible", title: "Leitura de temperatura do motor implausível", severity: .moderate,
                summary: "A temperatura informada está no extremo da escala do sensor, o que costuma indicar leitura inválida e não a temperatura real.",
                evidence: ["Temperatura do líquido de arrefecimento: \(fmt(temp)) °C"],
                possibleCauses: ["Circuito do sensor aberto ou em curto", "Conector do sensor solto ou oxidado", "Sensor de temperatura com defeito"],
                checks: ["Inspecionar o conector e o chicote do sensor de temperatura.", "Verificar se há códigos P0115–P0118."],
                nextTest: "Medir a resistência do sensor e a tensão de referência no conector."))
            return
        }
        if temp >= thresholds.overheatC {
            let critical = temp >= thresholds.criticalOverheatC
            findings.append(Finding(
                id: "coolant-high", title: "Temperatura do motor elevada", severity: critical ? .critical : .high,
                summary: critical
                    ? "A temperatura do motor está muito acima da faixa usual de trabalho. Pare o veículo em local seguro e desligue o motor."
                    : "A temperatura do motor está acima da faixa usual de trabalho.",
                evidence: ["Temperatura do líquido de arrefecimento: \(fmt(temp)) °C", "Limite genérico usado: \(fmt(thresholds.overheatC)) °C"],
                possibleCauses: ["Nível baixo do líquido de arrefecimento", "Eletroventilador não está acionando", "Válvula termostática travada fechada", "Radiador obstruído", "Bomba d'água com baixa vazão"],
                checks: ["Com o motor frio, verificar o nível do líquido de arrefecimento. Nunca abra o reservatório com o motor quente.", "Observar se o eletroventilador entra em funcionamento.", "Procurar vazamentos."],
                nextTest: "Acompanhar a temperatura no painel de sensores e verificar a temperatura em que o eletroventilador liga."))
            return
        }
        guard engineRunning == true else { return }
        guard temp < thresholds.warmEngineC else { return }
        guard let runtime = latest(PID.runTime) else {
            insufficient.append("Aquecimento do motor: o motor está a \(fmt(temp)) °C, mas o veículo não informa o tempo desde a partida (PID 1F), então não dá para dizer se o aquecimento está lento.")
            return
        }
        if runtime >= thresholds.warmupSeconds {
            findings.append(Finding(
                id: "coolant-slow-warmup", title: "Motor demora a aquecer", severity: .low,
                summary: "O motor está em funcionamento há bastante tempo e ainda não atingiu a temperatura de trabalho.",
                evidence: ["Temperatura do líquido de arrefecimento: \(fmt(temp)) °C", "Tempo desde a partida: \(fmt(runtime / 60)) min"],
                possibleCauses: ["Válvula termostática travada aberta", "Sensor de temperatura indicando abaixo do real", "Uso em temperatura ambiente muito baixa com trajetos de pouca carga"],
                checks: ["Comparar a leitura do sensor com a temperatura real do motor (termômetro infravermelho na carcaça da válvula termostática).", "Observar se a mangueira superior do radiador esquenta logo após a partida a frio (indício de termostática aberta)."],
                nextTest: "Registrar a curva de aquecimento desde a partida a frio no gráfico do sensor."))
        }
    }

    // MARK: - Correções de combustível

    mutating func checkFuelTrims() {
        guard let longTerm = latest(PID.longTrimB1) else {
            insufficient.append(missing(PID.longTrimB1, "Correção de combustível de longo prazo (LTFT)"))
            return
        }
        if let temp = latest(PID.coolantTemp), temp < thresholds.warmEngineC {
            insufficient.append("Correções de combustível: motor ainda frio (\(fmt(temp)) °C). As correções só são avaliadas com o motor aquecido.")
            return
        }
        let shortSamples = values(PID.shortTrimB1).suffix(10).map { $0.value }
        let shortTerm = shortSamples.isEmpty ? nil : mean(Array(shortSamples))
        let total = longTerm + (shortTerm ?? 0)
        let magnitude = max(abs(longTerm), abs(total))
        guard magnitude >= thresholds.trimWarning else { return }

        let lean = (abs(longTerm) >= abs(total) ? longTerm : total) > 0
        var evidence = ["LTFT banco 1: \(fmt(longTerm, 1)) %"]
        if let shortTerm { evidence.append("STFT banco 1 (média recente): \(fmt(shortTerm, 1)) %") }
        evidence.append("Correção total: \(fmt(total, 1)) %")
        evidence.append("Limite genérico de atenção: ±\(fmt(thresholds.trimWarning)) %")
        var causes = lean
            ? ["Entrada falsa de ar após a borboleta", "Pressão ou vazão de combustível insuficiente", "Bicos injetores parcialmente obstruídos", "Leitura incorreta do sensor de carga (MAP/MAF)", "Vazamento no escapamento antes da sonda"]
            : ["Pressão de combustível acima do especificado", "Bico injetor com vazamento", "Sensor de temperatura indicando motor mais frio que o real", "Válvula de purga do cânister aberta", "Filtro de ar muito obstruído"]
        if input.vehicle?.isFlexFuel == true {
            causes.insert("Troca recente de combustível (gasolina ↔ etanol): veículos flex mantêm correções altas enquanto reaprendem a mistura", at: 0)
        }
        findings.append(Finding(
            id: lean ? "fuel-trim-lean" : "fuel-trim-rich",
            title: lean ? "Correção de combustível positiva elevada (tendência a mistura pobre)" : "Correção de combustível negativa elevada (tendência a mistura rica)",
            severity: magnitude >= thresholds.trimHigh ? .high : .moderate,
            summary: lean
                ? "A ECU está acrescentando combustível além do normal para manter a mistura."
                : "A ECU está retirando combustível além do normal para manter a mistura.",
            evidence: evidence,
            possibleCauses: causes,
            checks: lean
                ? ["Inspecionar mangueiras de vácuo e a junta do coletor.", "Verificar pressão de combustível e filtro.", "Conferir a leitura do MAP com a ignição ligada e o motor parado (deve ficar próxima da pressão atmosférica local)."]
                : ["Conferir a leitura de temperatura do motor.", "Verificar a pressão de combustível.", "Inspecionar o filtro de ar e a válvula de purga."],
            nextTest: "Comparar as correções em marcha lenta e a cerca de 2500 rpm estáveis: se a correção só é alta em marcha lenta, a hipótese de entrada falsa de ar ganha força; se é alta em toda a faixa, investigue a alimentação de combustível."))
    }

    // MARK: - Marcha lenta

    mutating func checkIdle() {
        let rpmSamples = values(PID.rpm)
        guard let last = rpmSamples.last else {
            insufficient.append(missing(PID.rpm, "Marcha lenta"))
            return
        }
        let start = last.time.addingTimeInterval(-thresholds.idleWindowSeconds)
        let window = rpmSamples.filter { $0.time >= start }.map { $0.value }
        guard window.count >= thresholds.idleMinSamples else {
            insufficient.append("Marcha lenta: são necessárias ao menos \(thresholds.idleMinSamples) leituras de rotação nos últimos \(Int(thresholds.idleWindowSeconds)) s (há \(window.count)).")
            return
        }
        guard window.allSatisfy({ $0 > 300 }) else { return }
        let speeds = values(PID.speed).filter { $0.time >= start }.map { $0.value }
        guard !speeds.isEmpty else {
            insufficient.append("Marcha lenta: sem leitura de velocidade no período, não dá para confirmar que o veículo estava parado.")
            return
        }
        guard speeds.allSatisfy({ $0 == 0 }) else {
            insufficient.append("Marcha lenta: o veículo estava em movimento no período analisado. Para avaliar a marcha lenta, deixe o veículo parado por \(Int(thresholds.idleWindowSeconds)) s com o motor aquecido.")
            return
        }
        let throttle = values(PID.throttle).filter { $0.time >= start }.map { $0.value }
        if let low = throttle.min(), let high = throttle.max(), high - low > 3 {
            insufficient.append("Marcha lenta: a borboleta variou no período analisado; a oscilação de rotação não foi avaliada.")
            return
        }
        if let temp = latest(PID.coolantTemp), temp < thresholds.warmEngineC {
            insufficient.append("Marcha lenta: motor ainda frio (\(fmt(temp)) °C). A rotação varia normalmente durante o aquecimento.")
            return
        }
        let low = window.min() ?? 0, high = window.max() ?? 0
        let deviation = stdDev(window)
        guard high - low > thresholds.idleRangeRPM || deviation > thresholds.idleStdDevRPM else { return }
        findings.append(Finding(
            id: "idle-unstable", title: "Oscilação de rotação em marcha lenta", severity: .moderate,
            summary: "Com o veículo parado e a borboleta estável, a rotação variou mais do que o esperado.",
            evidence: ["Rotação mínima: \(fmt(low)) rpm", "Rotação máxima: \(fmt(high)) rpm", "Média: \(fmt(mean(window))) rpm", "Desvio padrão: \(fmt(deviation)) rpm",
                       "Leituras analisadas: \(window.count) em \(Int(thresholds.idleWindowSeconds)) s"],
            possibleCauses: ["Atuador de marcha lenta ou corpo de borboleta sujo", "Entrada falsa de ar", "Falhas de combustão (velas, cabos, bobina)", "Mistura irregular (ver correções de combustível)", "Cargas elétricas ou ar-condicionado entrando e saindo"],
            checks: ["Repetir a medição com ar-condicionado e faróis desligados.", "Verificar se há códigos P0300–P0304 ou P0505–P0507.", "Inspecionar e limpar o corpo de borboleta."],
            nextTest: "Acompanhar no gráfico a rotação junto com STFT e avanço de ignição durante a oscilação."))
    }

    // MARK: - Tensão

    mutating func checkVoltage() {
        let fromECU = latest(PID.moduleVoltage)
        guard let voltage = fromECU ?? input.adapterVoltage else {
            insufficient.append("Tensão: nem a ECU (PID 42) nem o adaptador informaram a tensão.")
            return
        }
        let source = fromECU != nil ? "informada pela ECU (PID 42)" : "medida pelo adaptador no conector OBD"
        guard let running = engineRunning else {
            insufficient.append("Tensão: sem leitura de rotação, não dá para saber se o motor está ligado e avaliar a carga do alternador.")
            return
        }
        let evidence = ["Tensão \(source): \(fmt(voltage, 2)) V", "Motor: \(running ? "em funcionamento" : "desligado")"]
        if running, voltage < thresholds.chargingLowV {
            findings.append(Finding(
                id: "voltage-low-running", title: "Tensão baixa com o motor em funcionamento", severity: .moderate,
                summary: "Com o motor ligado, a tensão está abaixo do que normalmente se observa com o alternador carregando.",
                evidence: evidence + ["Limite genérico usado: \(fmt(thresholds.chargingLowV, 1)) V"],
                possibleCauses: ["Alternador ou regulador de tensão com baixa carga", "Correia do alternador frouxa", "Mau contato em terminais da bateria ou pontos de massa", "Muitas cargas elétricas ligadas em marcha lenta"],
                checks: ["Medir a tensão direto nos bornes da bateria com multímetro, com o motor ligado.", "Inspecionar terminais e a correia do alternador."],
                nextTest: "Medir a tensão nos bornes a cerca de 2000 rpm com e sem cargas elétricas ligadas."))
        } else if running, voltage > thresholds.chargingHighV {
            findings.append(Finding(
                id: "voltage-high-running", title: "Tensão alta com o motor em funcionamento", severity: .high,
                summary: "A tensão está acima do usual para o sistema de carga.",
                evidence: evidence + ["Limite genérico usado: \(fmt(thresholds.chargingHighV, 1)) V"],
                possibleCauses: ["Regulador de tensão do alternador com defeito", "Mau contato no circuito de referência do regulador"],
                checks: ["Confirmar a tensão nos bornes da bateria com multímetro."],
                nextTest: "Medir a tensão nos bornes em diferentes rotações."))
        } else if !running, voltage < thresholds.restingLowV {
            findings.append(Finding(
                id: "voltage-low-resting", title: "Tensão baixa com o motor desligado", severity: .low,
                summary: "A tensão em repouso está baixa, o que pode indicar bateria descarregada.",
                evidence: evidence + ["Limite genérico usado: \(fmt(thresholds.restingLowV, 1)) V"],
                possibleCauses: ["Bateria descarregada ou em fim de vida", "Consumo com a ignição ligada por tempo prolongado durante o diagnóstico"],
                checks: ["Medir a tensão nos bornes após algumas horas de repouso."],
                nextTest: "Teste de carga da bateria."))
        }
    }

    // MARK: - Leituras inconsistentes

    mutating func checkConsistency() {
        if let rpm = latest(PID.rpm), let speed = latest(PID.speed), rpm == 0, speed > 5 {
            findings.append(Finding(
                id: "rpm-speed-mismatch", title: "Leituras inconsistentes de rotação e velocidade", severity: .low,
                summary: "A ECU informa o veículo em movimento com rotação zero.",
                evidence: ["Rotação: \(fmt(rpm)) rpm", "Velocidade: \(fmt(speed)) km/h"],
                possibleCauses: ["Veículo em movimento com o motor desligado", "Sinal de rotação ausente", "Sinal de velocidade incorreto"],
                checks: ["Repetir a leitura com o veículo parado e o motor em marcha lenta."],
                nextTest: "Comparar a velocidade lida com a do velocímetro."))
        }
        if let temp = latest(PID.intakeTemp), temp <= -40 || temp >= 215 {
            findings.append(Finding(
                id: "iat-implausible", title: "Leitura de temperatura do ar implausível", severity: .low,
                summary: "A temperatura do ar de admissão está no extremo da escala do sensor.",
                evidence: ["Temperatura do ar de admissão: \(fmt(temp)) °C"],
                possibleCauses: ["Circuito do sensor aberto ou em curto", "Conector solto", "Sensor com defeito"],
                checks: ["Inspecionar conector e chicote do sensor.", "Verificar se há códigos P0110–P0113."],
                nextTest: "Medir a resistência do sensor."))
        }
        if let map = latest(PID.intakePressure), let rpm = latest(PID.rpm), let speed = latest(PID.speed),
           speed == 0, rpm > 500, rpm < 1200, map >= thresholds.idleMapHighKPa {
            findings.append(Finding(
                id: "map-high-idle", title: "Pressão do coletor alta em marcha lenta", severity: .low,
                summary: "Em marcha lenta, o vácuo no coletor está menor do que o usual em motores aspirados.",
                evidence: ["MAP: \(fmt(map)) kPa", "Rotação: \(fmt(rpm)) rpm", "Velocidade: 0 km/h", "Limite genérico usado: \(fmt(thresholds.idleMapHighKPa)) kPa"],
                possibleCauses: ["Entrada falsa de ar", "Sensor MAP com leitura incorreta", "Sincronismo do motor fora de ponto", "Carga elevada em marcha lenta"],
                checks: ["Com a ignição ligada e o motor parado, o MAP deve ficar próximo da pressão atmosférica local.", "Inspecionar mangueiras de vácuo."],
                nextTest: "Medir o vácuo do coletor com vacuômetro e comparar com a leitura do sensor."))
        }
    }

    // MARK: - Sensores sem resposta

    mutating func checkSilentSensors() {
        let silent = input.statuses
            .filter { $0.value == .noResponse && input.supportedPIDs.contains($0.key) }
            .keys.sorted()
        guard !silent.isEmpty else { return }
        let names = silent.map { pid in
            (PIDCatalog.definition(for: pid)?.name ?? "PID") + String(format: " (PID %02X)", pid)
        }
        findings.append(Finding(
            id: "silent-sensors", title: "Sensores suportados que não responderam", severity: .info,
            summary: "A ECU declarou suportar estes dados, mas não respondeu na última consulta. Ausência de resposta não significa componente com defeito.",
            evidence: names,
            possibleCauses: ["Consulta rápida demais para o adaptador ou para a linha de comunicação", "Instabilidade na conexão com o adaptador", "A ECU só fornece o dado em certas condições (por exemplo, motor em funcionamento)"],
            checks: ["Aumentar o intervalo entre consultas nas Configurações.", "Verificar a qualidade da conexão na tela Conectar."],
            nextTest: "Repetir a leitura com o motor em funcionamento e menos sensores selecionados."))
    }
}
