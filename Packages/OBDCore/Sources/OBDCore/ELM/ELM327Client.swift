import Foundation

public enum LinkQuality: String, Sendable {
    case unknown, good, fair, poor

    public var label: String {
        switch self {
        case .unknown: return "Ainda sem dados"
        case .good: return "Boa"
        case .fair: return "Regular"
        case .poor: return "Ruim"
        }
    }
}

/// Estatísticas da troca de comandos, usadas para estimar a qualidade da conexão.
public struct LinkStats: Sendable, Equatable {
    public var commandsSent = 0
    public var timeouts = 0
    public var invalidResponses = 0
    public var lastRoundTrip: TimeInterval?
    public var averageRoundTrip: TimeInterval?

    public init() {}

    public var failureRatio: Double {
        commandsSent == 0 ? 0 : Double(timeouts + invalidResponses) / Double(commandsSent)
    }

    public var quality: LinkQuality {
        guard commandsSent >= 10 else { return .unknown }
        let average = averageRoundTrip ?? 0
        if failureRatio < 0.02 && average < 0.5 { return .good }
        if failureRatio < 0.10 { return .fair }
        return .poor
    }

    mutating func record(roundTrip: TimeInterval) {
        lastRoundTrip = roundTrip
        if let current = averageRoundTrip {
            averageRoundTrip = current * 0.9 + roundTrip * 0.1
        } else {
            averageRoundTrip = roundTrip
        }
    }
}

/// Uma troca com o adaptador: o comando enviado e o texto bruto recebido.
public struct TrafficEntry: Sendable, Identifiable, Equatable {
    public let id: Int
    public let time: Date
    public let command: String
    /// Resposta bruta do adaptador, ou a descrição da falha entre ‹ ›.
    public let response: String
    public let duration: TimeInterval
}

/// Envia comandos a um adaptador compatível com ELM327 e devolve as linhas da resposta.
///
/// Garante um comando por vez, intervalo mínimo entre comandos (para não sobrecarregar
/// o adaptador), tempo limite por comando e tratamento de perda de conexão.
public actor ELM327Client {

    public struct Configuration: Sendable {
        public var defaultTimeout: TimeInterval = 5
        /// Pausa mínima entre o fim de um comando e o início do próximo.
        public var minCommandInterval: TimeInterval = 0.05
        public init() {}
    }

    private let transport: OBDTransport
    private let config: Configuration

    private var buffer: [UInt8] = []
    private var pending: CheckedContinuation<[String], Error>?
    private var pendingToken = 0
    private var timeoutTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var isOpen = false
    private var lastCommandEnd = Date.distantPast
    private var disconnectHandler: (@Sendable (String?) -> Void)?

    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public private(set) var stats = LinkStats()

    private var traffic: [TrafficEntry] = []
    private var trafficCounter = 0
    private static let trafficLimit = 400

    /// Últimas trocas com o adaptador, da mais antiga para a mais recente.
    public func trafficLog() -> [TrafficEntry] { traffic }

    private func record(_ command: String, _ response: String, since started: Date) {
        trafficCounter += 1
        traffic.append(TrafficEntry(id: trafficCounter, time: started, command: command,
                                    response: response, duration: Date().timeIntervalSince(started)))
        if traffic.count > Self.trafficLimit {
            traffic.removeFirst(traffic.count - Self.trafficLimit)
        }
    }

    public init(transport: OBDTransport, configuration: Configuration = Configuration()) {
        self.transport = transport
        self.config = configuration
    }

    public var isConnected: Bool { isOpen }

    public func setDisconnectHandler(_ handler: (@Sendable (String?) -> Void)?) {
        disconnectHandler = handler
    }

    public func noteInvalidResponse() {
        stats.invalidResponses += 1
    }

    public func open() async throws {
        do {
            try await transport.open()
        } catch let error as OBDError {
            throw error
        } catch {
            throw OBDError.transport(error.localizedDescription)
        }
        isOpen = true
        let stream = transport.events
        pumpTask = Task { [weak self] in
            for await event in stream {
                await self?.handle(event)
            }
            await self?.handle(.disconnected(nil))
        }
    }

    /// Encerra a conexão a pedido do app. Não aciona o aviso de perda de conexão.
    public func close() async {
        isOpen = false
        failPending(OBDError.notConnected)
        pumpTask?.cancel()
        pumpTask = nil
        await transport.close()
    }

    /// Envia um comando (sem o CR final) e aguarda o prompt `>`.
    public func send(_ command: String, timeout: TimeInterval? = nil) async throws -> [String] {
        await acquire()
        defer { release() }

        guard isOpen else { throw OBDError.notConnected }
        let wait = config.minCommandInterval - Date().timeIntervalSince(lastCommandEnd)
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        guard isOpen else { throw OBDError.notConnected }

        buffer.removeAll(keepingCapacity: true)
        stats.commandsSent += 1
        let started = Date()
        do {
            try await transport.write(Data((command + "\r").utf8))
            let lines = try await awaitPrompt(timeout: timeout ?? config.defaultTimeout)
            lastCommandEnd = Date()
            stats.record(roundTrip: lastCommandEnd.timeIntervalSince(started))
            record(command, lines.joined(separator: " ⏎ "), since: started)
            let key = Self.compact(command)
            // Remove o eco do comando (presente enquanto ATE0 não foi aplicado).
            return lines.filter { Self.compact($0) != key }
        } catch let error as OBDError {
            lastCommandEnd = Date()
            if error == .timeout { stats.timeouts += 1 }
            record(command, error == .timeout ? "‹sem resposta do adaptador›" : "‹\(error.localizedDescription)›", since: started)
            throw error
        } catch {
            lastCommandEnd = Date()
            record(command, "‹\(error.localizedDescription)›", since: started)
            throw OBDError.transport(error.localizedDescription)
        }
    }

    // MARK: - Recepção

    private func handle(_ event: TransportEvent) {
        switch event {
        case .data(let data):
            buffer.append(contentsOf: data)
            if pending == nil, buffer.count > 8192 {
                buffer.removeAll(keepingCapacity: true)
            }
            completeIfPromptArrived()
        case .disconnected(let reason):
            guard isOpen else { return }
            isOpen = false
            failPending(OBDError.connectionLost)
            disconnectHandler?(reason)
        }
    }

    private func awaitPrompt(timeout: TimeInterval) async throws -> [String] {
        pendingToken += 1
        let token = pendingToken
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            if buffer.contains(0x3E) {
                completeIfPromptArrived()
                return
            }
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if Task.isCancelled { return }
                await self?.timeoutFired(token)
            }
        }
    }

    private func completeIfPromptArrived() {
        guard let continuation = pending, let index = buffer.firstIndex(of: 0x3E) else { return }
        let bytes = Array(buffer[..<index])
        buffer.removeAll(keepingCapacity: true)
        pending = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(returning: Self.lines(from: bytes))
    }

    private func timeoutFired(_ token: Int) {
        guard token == pendingToken else { return }
        failPending(OBDError.timeout)
    }

    private func failPending(_ error: Error) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(throwing: error)
    }

    // MARK: - Exclusão mútua (um comando por vez)

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // MARK: - Texto

    static func compact(_ text: String) -> String {
        text.uppercased().filter { !$0.isWhitespace }
    }

    static func lines(from bytes: [UInt8]) -> [String] {
        let text = String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self)
        return text
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
