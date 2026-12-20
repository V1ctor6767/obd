import Foundation

/// Erros da comunicação com o adaptador e com a ECU.
public enum OBDError: Error, Equatable, Sendable {
    case notConnected
    case timeout
    case connectionLost
    /// O adaptador respondeu "NO DATA": a ECU não respondeu a este pedido.
    case noData
    /// O adaptador não conseguiu estabelecer comunicação com a ECU.
    case unableToConnect
    /// O adaptador respondeu "?" (comando não reconhecido).
    case unknownCommand
    case adapterError(String)
    case invalidResponse(String)
    case negativeResponse(service: UInt8, code: UInt8)
    case notAnELM327(String)
    case transport(String)
}

extension OBDError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Não há conexão com o adaptador."
        case .timeout: return "O adaptador não respondeu no tempo esperado."
        case .connectionLost: return "A comunicação com o adaptador foi interrompida."
        case .noData: return "A ECU não respondeu a este pedido (NO DATA)."
        case .unableToConnect:
            return "O adaptador não conseguiu comunicar com a ECU. Verifique se a ignição está ligada e se o adaptador está bem encaixado."
        case .unknownCommand: return "O adaptador não reconheceu o comando."
        case .adapterError(let text): return "Erro informado pelo adaptador: \(text)"
        case .invalidResponse(let text): return "Resposta inválida: \(text)"
        case .negativeResponse(let service, let code):
            return String(format: "A ECU recusou o serviço %02X (código %02X).", service, code)
        case .notAnELM327(let text):
            return "O dispositivo não se identificou como ELM327 (resposta: \(text.isEmpty ? "vazia" : text))."
        case .transport(let text): return "Falha no meio de comunicação: \(text)"
        }
    }
}

public enum TransportKind: String, Codable, Sendable {
    case ble
    case wifi
    /// Usado somente por testes automatizados.
    case simulated

    public var label: String {
        switch self {
        case .ble: return "Bluetooth LE"
        case .wifi: return "Wi-Fi"
        case .simulated: return "SIMULADO (testes)"
        }
    }
}

public enum TransportEvent: Sendable {
    case data(Data)
    case disconnected(String?)
}

/// Canal de bytes até o adaptador. Cada tipo de adaptador (BLE, Wi-Fi, ...)
/// implementa este protocolo; o restante do app não conhece o meio físico.
///
/// `events` é consumido uma única vez. Para reconectar, crie um novo transporte.
public protocol OBDTransport: AnyObject, Sendable {
    var kind: TransportKind { get }
    var displayName: String { get }
    var events: AsyncStream<TransportEvent> { get }
    func open() async throws
    func write(_ data: Data) async throws
    func close() async
}
