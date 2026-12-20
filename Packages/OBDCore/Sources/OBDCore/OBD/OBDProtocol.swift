import Foundation

/// Protocolos OBD conforme a numeração do ELM327 (comando ATDPN).
public enum OBDProtocol: String, Codable, Sendable, CaseIterable {
    case unknown
    case j1850pwm
    case j1850vpw
    case iso9141
    case kwp5baud
    case kwpFast
    case can11b500
    case can29b500
    case can11b250
    case can29b250
    case j1939

    public var elmCode: String {
        switch self {
        case .unknown: return "0"
        case .j1850pwm: return "1"
        case .j1850vpw: return "2"
        case .iso9141: return "3"
        case .kwp5baud: return "4"
        case .kwpFast: return "5"
        case .can11b500: return "6"
        case .can29b500: return "7"
        case .can11b250: return "8"
        case .can29b250: return "9"
        case .j1939: return "A"
        }
    }

    public var displayName: String {
        switch self {
        case .unknown: return "Não identificado"
        case .j1850pwm: return "SAE J1850 PWM"
        case .j1850vpw: return "SAE J1850 VPW"
        case .iso9141: return "ISO 9141-2"
        case .kwp5baud: return "ISO 14230-4 KWP2000 (5 baud init)"
        case .kwpFast: return "ISO 14230-4 KWP2000 (fast init)"
        case .can11b500: return "ISO 15765-4 CAN (11 bit, 500 kbps)"
        case .can29b500: return "ISO 15765-4 CAN (29 bit, 500 kbps)"
        case .can11b250: return "ISO 15765-4 CAN (11 bit, 250 kbps)"
        case .can29b250: return "ISO 15765-4 CAN (29 bit, 250 kbps)"
        case .j1939: return "SAE J1939 CAN"
        }
    }

    public var isCAN: Bool {
        switch self {
        case .can11b500, .can29b500, .can11b250, .can29b250, .j1939: return true
        default: return false
        }
    }

    /// Interpreta a resposta do ATDPN, por exemplo "A5" (automático, protocolo 5) ou "6".
    public static func fromELM(_ response: String) -> OBDProtocol {
        var text = ELM327Client.compact(response)
        if text.count == 2, text.hasPrefix("A") { text.removeFirst() }
        return allCases.first { $0 != .unknown && $0.elmCode == text } ?? .unknown
    }

    /// Ordem das tentativas manuais quando a busca automática do adaptador falha.
    static let manualSearchOrder: [OBDProtocol] = [
        .kwpFast, .kwp5baud, .iso9141, .can11b500, .can29b500, .can11b250, .can29b250
    ]
}
