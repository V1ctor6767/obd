import Foundation

/// Prova de que o usuário confirmou a limpeza das falhas na interface.
/// `OBDService.clearDTCs` só pode ser chamado com este valor — o app nunca apaga falhas sozinho.
public struct ClearConfirmation: Sendable {
    public let confirmedAt: Date
    public init(userConfirmedAt date: Date) {
        self.confirmedAt = date
    }
}

/// Serviços OBD2 padronizados sobre um adaptador ELM327.
///
/// Só usa os serviços genéricos 01, 02, 03, 04, 07, 09 e 0A. O único que altera
/// algo na ECU é o 04 (limpeza das falhas), e ele exige `ClearConfirmation`.
/// Nenhum comando proprietário de fabricante é enviado.
public actor OBDService {

    public struct ConnectionInfo: Sendable, Equatable {
        public let adapterVersion: String
        public let obdProtocol: OBDProtocol
        /// `true` quando a busca automática do adaptador encontrou o protocolo.
        public let protocolAutoDetected: Bool
        public let supportedPIDs: Set<UInt8>
        public let transportKind: TransportKind
        public let transportName: String
    }

    public enum Stage: Sendable, Equatable {
        case openingTransport
        case resettingAdapter
        case configuringAdapter
        case searchingProtocol(String)
        case readingCapabilities
        case ready

        public var label: String {
            switch self {
            case .openingTransport: return "Abrindo conexão com o adaptador…"
            case .resettingAdapter: return "Reiniciando o adaptador…"
            case .configuringAdapter: return "Configurando o adaptador…"
            case .searchingProtocol(let name): return "Procurando a ECU (\(name))…"
            case .readingCapabilities: return "Lendo os sensores suportados…"
            case .ready: return "Conectado"
            }
        }
    }

    private let elm: ELM327Client
    private let transport: OBDTransport

    public private(set) var supportedPIDs: Set<UInt8> = []
    public private(set) var obdProtocol: OBDProtocol = .unknown
    private var capabilitiesKnown = false

    /// Leituras seguidas sem resposta da ECU. Zera a cada leitura bem-sucedida.
    public private(set) var consecutiveFailures = 0
    /// Temporização conservadora (ATAT0 + ATST64): mais lenta, porém tolerante a centrais lentas.
    public private(set) var slowTiming = false
    private var recoveryAttempts = 0

    public init(transport: OBDTransport, configuration: ELM327Client.Configuration = ELM327Client.Configuration()) {
        self.transport = transport
        self.elm = ELM327Client(transport: transport, configuration: configuration)
    }

    public func setDisconnectHandler(_ handler: (@Sendable (String?) -> Void)?) async {
        await elm.setDisconnectHandler(handler)
    }

    public func linkStats() async -> LinkStats {
        await elm.stats
    }

    public func trafficLog() async -> [TrafficEntry] {
        await elm.trafficLog()
    }

    public func disconnect() async {
        await elm.close()
    }

    // MARK: - Conexão

    public func connect(tryManualProtocols: Bool = true, slowTiming: Bool = false,
                        progress: (@Sendable (Stage) -> Void)? = nil) async throws -> ConnectionInfo {
        progress?(.openingTransport)
        try await elm.open()
        do {
            progress?(.resettingAdapter)
            var version = ((try? await elm.send("ATZ", timeout: 8)) ?? []).joined(separator: " ")
            if !version.uppercased().contains("ELM") {
                version = try await elm.send("ATI", timeout: 5).joined(separator: " ")
            }
            guard let range = version.uppercased().range(of: "ELM") else {
                throw OBDError.notAnELM327(version)
            }
            let offset = version.uppercased().distance(from: version.uppercased().startIndex, to: range.lowerBound)
            let adapterVersion = String(version.dropFirst(offset))

            progress?(.configuringAdapter)
            // Eco, quebras de linha, espaços e cabeçalhos desligados; temporização adaptativa.
            self.slowTiming = slowTiming
            try await configureAdapter()

            let (firstBitmap, auto) = try await findProtocol(tryManual: tryManualProtocols, progress: progress)

            progress?(.readingCapabilities)
            await loadSupportedPIDs(first: firstBitmap)
            if let lines = try? await elm.send("ATDPN", timeout: 3) {
                obdProtocol = OBDProtocol.fromELM(lines.joined())
            }
            progress?(.ready)
            return ConnectionInfo(adapterVersion: adapterVersion, obdProtocol: obdProtocol,
                                  protocolAutoDetected: auto, supportedPIDs: supportedPIDs,
                                  transportKind: transport.kind, transportName: transport.displayName)
        } catch {
            await elm.close()
            throw error
        }
    }

    private func configureAdapter() async throws {
        for command in ["ATE0", "ATL0", "ATS0", "ATH0"] {
            try await configure(command)
        }
        if slowTiming {
            // Sem temporização adaptativa e com espera de 400 ms por resposta.
            try await configure("ATAT0")
            try await configure("ATST64")
        } else {
            try await configure("ATAT1")
        }
    }

    /// Restabelece a sessão com a ECU sem derrubar a conexão com o adaptador.
    ///
    /// Necessário quando a ECU para de responder com o adaptador ainda conectado —
    /// por exemplo após a partida do motor (a queda de tensão encerra a sessão na
    /// linha K) ou após desligar e religar a ignição. Também cobre o caso de o
    /// próprio adaptador ter reiniciado e voltado à configuração de fábrica.
    public func reestablishECULink() async -> Bool {
        recoveryAttempts += 1
        // A partir da segunda tentativa seguida, passa à temporização conservadora.
        if recoveryAttempts >= 2 { slowTiming = true }
        do {
            try await configure("ATPC")
            try await configureAdapter()
            if obdProtocol != .unknown {
                try await configure("ATSP" + obdProtocol.elmCode)
                if (try? await request(mode: 0x01, pid: 0x00, timeout: 15)) != nil {
                    return recovered()
                }
                guard await elm.isConnected else { return false }
            }
            try await configure("ATSP0")
            guard (try? await request(mode: 0x01, pid: 0x00, timeout: 25)) != nil else { return false }
            if let lines = try? await elm.send("ATDPN", timeout: 3) {
                let found = OBDProtocol.fromELM(lines.joined())
                if found != .unknown { obdProtocol = found }
            }
            return recovered()
        } catch {
            return false
        }
    }

    private func recovered() -> Bool {
        consecutiveFailures = 0
        recoveryAttempts = 0
        return true
    }

    /// Comandos de configuração: alguns clones não aceitam todos, então "?" e
    /// tempo esgotado são tolerados. Perda de conexão não é.
    private func configure(_ command: String) async throws {
        do {
            _ = try await elm.send(command, timeout: 3)
        } catch OBDError.timeout {
        } catch OBDError.unknownCommand {
        }
    }

    private func findProtocol(tryManual: Bool,
                              progress: (@Sendable (Stage) -> Void)?) async throws -> ([[UInt8]], Bool) {
        progress?(.searchingProtocol("busca automática"))
        try await configure("ATSP0")
        do {
            // A inicialização lenta da linha K pode levar vários segundos.
            return (try await request(mode: 0x01, pid: 0x00, timeout: 25), true)
        } catch let error as OBDError {
            let retryable = error == .unableToConnect || error == .noData || error == .timeout
            guard tryManual, retryable else { throw error }
        }
        for candidate in OBDProtocol.manualSearchOrder {
            progress?(.searchingProtocol(candidate.displayName))
            try await configure("ATSP" + candidate.elmCode)
            if let bitmap = try? await request(mode: 0x01, pid: 0x00, timeout: 12) {
                return (bitmap, false)
            }
            guard await elm.isConnected else { throw OBDError.connectionLost }
        }
        throw OBDError.unableToConnect
    }

    private func loadSupportedPIDs(first: [[UInt8]]) async {
        var found = Set<UInt8>()
        var base: UInt8 = 0x00
        var messages = first
        while true {
            var hasNextRange = false
            for message in messages where message.count >= 6 {
                for bit in 0..<32 {
                    let byte = message[2 + bit / 8]
                    let mask = UInt8(0x80) >> UInt8(bit % 8)
                    guard byte & mask != 0 else { continue }
                    if bit == 31 {
                        hasNextRange = true
                    } else {
                        found.insert(base + UInt8(bit + 1))
                    }
                }
            }
            guard hasNextRange, base < 0xC0 else { break }
            base += 0x20
            guard let next = try? await request(mode: 0x01, pid: base) else { break }
            messages = next
        }
        supportedPIDs = found
        capabilitiesKnown = true
    }

    // MARK: - Pedido genérico

    /// Envia um pedido OBD e devolve somente as mensagens que respondem a ele
    /// (modo + 0x40 e mesmo PID). Qualquer outra coisa é tratada como resposta inválida.
    func request(mode: UInt8, pid: UInt8?, extra: [UInt8] = [], timeout: TimeInterval? = nil) async throws -> [[UInt8]] {
        var command = String(format: "%02X", mode)
        if let pid { command += String(format: "%02X", pid) }
        for byte in extra { command += String(format: "%02X", byte) }

        let lines = try await elm.send(command, timeout: timeout)
        let messages: [[UInt8]]
        do {
            messages = try ELMResponseParser.messages(from: lines)
        } catch let error as OBDError {
            if case .invalidResponse = error { await elm.noteInvalidResponse() }
            throw error
        }

        let expected = mode + 0x40
        let matching = messages.filter { message in
            guard message.first == expected else { return false }
            guard let pid else { return true }
            return message.count >= 2 && message[1] == pid
        }
        if !matching.isEmpty { return matching }
        if let negative = messages.first(where: { $0.count >= 3 && $0[0] == 0x7F && $0[1] == mode }) {
            throw OBDError.negativeResponse(service: mode, code: negative[2])
        }
        await elm.noteInvalidResponse()
        throw OBDError.invalidResponse(lines.joined(separator: " | "))
    }

    // MARK: - Sensores (serviço 01)

    public func readPID(_ pid: UInt8) async -> SensorStatus {
        guard let definition = PIDCatalog.definition(for: pid) else { return .notSupported }
        if capabilitiesKnown, !supportedPIDs.contains(pid) { return .notSupported }
        do {
            let messages = try await request(mode: 0x01, pid: pid)
            guard let value = definition.decode(Array(messages[0].dropFirst(2))) else { return .invalid }
            consecutiveFailures = 0
            return .available(value)
        } catch let error as OBDError {
            switch error {
            case .noData, .timeout, .unableToConnect, .adapterError:
                // O adaptador está vivo, mas a ECU não respondeu (ou o barramento caiu).
                consecutiveFailures += 1
                return .noResponse
            case .negativeResponse: return .noResponse
            case .connectionLost, .notConnected: return .connectionLost
            default: return .invalid
            }
        } catch {
            return .invalid
        }
    }

    public func readMonitors() async throws -> MonitorStatus? {
        do {
            let messages = try await request(mode: 0x01, pid: 0x01)
            return MonitorStatus.decode(Array(messages[0].dropFirst(2)))
        } catch OBDError.noData {
            return nil
        }
    }

    /// Tensão medida pelo próprio adaptador no conector OBD (ATRV). Não vem da ECU.
    public func readAdapterVoltage() async -> Double? {
        guard let lines = try? await elm.send("ATRV", timeout: 3) else { return nil }
        let text = lines.joined().uppercased().replacingOccurrences(of: "V", with: "")
        return Double(text.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - Falhas (serviços 03, 07, 0A e 04)

    public func readDTCs(_ kind: DTCKind) async throws -> DTCReadResult {
        do {
            let messages = try await request(mode: kind.mode, pid: nil, timeout: 8)
            return DTCReadResult(kind: kind, codes: DTC.parse(messages: messages), ecuResponded: true)
        } catch OBDError.noData {
            return DTCReadResult(kind: kind, codes: [], ecuResponded: false)
        } catch OBDError.negativeResponse {
            return DTCReadResult(kind: kind, codes: [], ecuResponded: false)
        }
    }

    /// Apaga os códigos de falha e os dados de diagnóstico associados (serviço 04).
    public func clearDTCs(confirmation: ClearConfirmation) async throws {
        _ = confirmation
        _ = try await request(mode: 0x04, pid: nil, timeout: 10)
    }

    // MARK: - Freeze frame (serviço 02)

    static let freezeFramePIDs: [UInt8] = [0x03, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x11]

    /// Devolve `nil` quando a ECU não tem quadro congelado ou não suporta o serviço.
    public func readFreezeFrame() async throws -> FreezeFrame? {
        let header: [[UInt8]]
        do {
            header = try await request(mode: 0x02, pid: 0x02, extra: [0x00])
        } catch OBDError.noData {
            return nil
        } catch OBDError.negativeResponse {
            return nil
        }
        let first = header[0]
        guard first.count >= 5, let dtc = DTC(byte1: first[3], byte2: first[4]) else { return nil }

        var values: [FreezeFrame.Value] = []
        for pid in Self.freezeFramePIDs {
            guard let definition = PIDCatalog.definition(for: pid) else { continue }
            do {
                let messages = try await request(mode: 0x02, pid: pid, extra: [0x00])
                // Resposta: 42 PID quadro dados...
                if let value = definition.decode(Array(messages[0].dropFirst(3))) {
                    values.append(FreezeFrame.Value(pid: pid, name: definition.name, unit: definition.unit, value: value))
                }
            } catch let error as OBDError {
                if error == .connectionLost || error == .notConnected { throw error }
            }
        }
        return FreezeFrame(dtc: dtc, values: values)
    }

    // MARK: - Identificação (serviço 09)

    public func readVIN() async -> String? {
        guard let messages = try? await request(mode: 0x09, pid: 0x02, timeout: 8) else { return nil }
        return Self.decodeVIN(messages: messages)
    }

    /// Identificação de calibração informada pela ECU (serviço 09, PID 04), quando disponível.
    public func readCalibrationID() async -> String? {
        guard let messages = try? await request(mode: 0x09, pid: 0x04, timeout: 8) else { return nil }
        let text = Self.asciiPayload(messages: messages)
        return text.isEmpty ? nil : text
    }

    /// Nome da ECU (serviço 09, PID 0A), quando disponível.
    public func readECUName() async -> String? {
        guard let messages = try? await request(mode: 0x09, pid: 0x0A, timeout: 8) else { return nil }
        let text = Self.asciiPayload(messages: messages)
        return text.isEmpty ? nil : text
    }

    /// Junta o texto das mensagens do serviço 09. Em cada mensagem, os três primeiros
    /// bytes são: 49, PID e número de itens (CAN) ou número de sequência (demais protocolos).
    static func asciiPayload(messages: [[UInt8]]) -> String {
        let ordered = messages.count > 1
            ? messages.sorted { ($0.count > 2 ? $0[2] : 0) < ($1.count > 2 ? $1[2] : 0) }
            : messages
        let bytes = ordered.flatMap { $0.dropFirst(3) }.filter { $0 >= 0x20 && $0 < 0x7F }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    static func decodeVIN(messages: [[UInt8]]) -> String? {
        let text = asciiPayload(messages: messages).uppercased()
        guard text.count >= 17 else { return nil }
        let vin = String(text.suffix(17))
        let allowed = Set("ABCDEFGHJKLMNPRSTUVWXYZ0123456789")
        return vin.allSatisfy { allowed.contains($0) } ? vin : nil
    }
}
