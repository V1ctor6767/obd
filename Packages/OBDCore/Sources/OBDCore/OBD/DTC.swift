import Foundation

public enum DTCKind: String, Codable, Sendable, CaseIterable {
    case confirmed, pending, permanent

    /// Serviço OBD correspondente.
    public var mode: UInt8 {
        switch self {
        case .confirmed: return 0x03
        case .pending: return 0x07
        case .permanent: return 0x0A
        }
    }

    public var label: String {
        switch self {
        case .confirmed: return "Confirmados"
        case .pending: return "Pendentes"
        case .permanent: return "Permanentes"
        }
    }
}

/// Código de diagnóstico (ex.: P0133).
public struct DTC: Sendable, Codable, Hashable, Identifiable {
    public let code: String
    public var id: String { code }

    public init(code: String) {
        self.code = code.uppercased()
    }

    /// Decodifica os dois bytes do código. Devolve `nil` para 0000 (posição vazia).
    public init?(byte1: UInt8, byte2: UInt8) {
        guard byte1 != 0 || byte2 != 0 else { return nil }
        let letters: [Character] = ["P", "C", "B", "U"]
        let letter = letters[Int(byte1 >> 6)]
        let digit1 = (byte1 >> 4) & 0x03
        let digit2 = byte1 & 0x0F
        self.code = "\(letter)\(digit1)" + String(format: "%X%02X", Int(digit2), Int(byte2))
    }

    /// Letra do sistema: P (motor/transmissão), C (chassi), B (carroceria), U (rede).
    public var systemLetter: Character { code.first ?? "P" }

    /// Códigos x1xxx (e P30xx–P33xx) são definidos pelo fabricante, não pela norma.
    public var isManufacturerSpecific: Bool {
        let chars = Array(code)
        guard chars.count == 5 else { return false }
        if chars[1] == "1" { return true }
        if chars[0] == "P", chars[1] == "3", let third = chars[2].hexDigitValue, third <= 3 { return true }
        return false
    }

    /// Interpreta as mensagens dos serviços 03, 07 e 0A (primeiro byte = 43, 47 ou 4A).
    ///
    /// No CAN a mensagem traz um byte de contagem antes dos códigos; nos demais
    /// protocolos traz sempre 6 bytes (3 códigos). A paridade distingue os dois casos.
    public static func parse(messages: [[UInt8]]) -> [DTC] {
        var result: [DTC] = []
        for message in messages {
            var payload = Array(message.dropFirst())
            if payload.count % 2 == 1 { payload.removeFirst() }
            var index = 0
            while index + 1 < payload.count {
                if let dtc = DTC(byte1: payload[index], byte2: payload[index + 1]), !result.contains(dtc) {
                    result.append(dtc)
                }
                index += 2
            }
        }
        return result
    }
}

public struct DTCReadResult: Sendable, Equatable {
    public let kind: DTCKind
    public let codes: [DTC]
    /// `false` quando a ECU não respondeu ao serviço (NO DATA). Isso pode significar
    /// "nenhum código" ou "serviço não suportado" — não é possível distinguir.
    public let ecuResponded: Bool
    public let readAt: Date

    public init(kind: DTCKind, codes: [DTC], ecuResponded: Bool, readAt: Date = Date()) {
        self.kind = kind
        self.codes = codes
        self.ecuResponded = ecuResponded
        self.readAt = readAt
    }
}

/// Estado dos monitores de prontidão (serviço 01, PID 01).
public struct MonitorStatus: Sendable, Codable, Equatable {

    public struct Monitor: Sendable, Codable, Equatable, Identifiable {
        public let name: String
        public let available: Bool
        public let complete: Bool
        public var id: String { name }
    }

    public let milOn: Bool
    public let dtcCount: Int
    public let isCompressionIgnition: Bool
    public let monitors: [Monitor]

    public var supportedMonitors: [Monitor] { monitors.filter { $0.available } }

    public static func decode(_ data: [UInt8]) -> MonitorStatus? {
        guard data.count >= 4 else { return nil }
        let a = data[0], b = data[1], c = data[2], d = data[3]
        let diesel = b & 0x08 != 0
        var monitors: [Monitor] = [
            Monitor(name: "Falhas de combustão (misfire)", available: b & 0x01 != 0, complete: b & 0x10 == 0),
            Monitor(name: "Sistema de combustível", available: b & 0x02 != 0, complete: b & 0x20 == 0),
            Monitor(name: "Componentes abrangentes", available: b & 0x04 != 0, complete: b & 0x40 == 0)
        ]
        let names: [String] = diesel
            ? ["Catalisador NMHC", "Pós-tratamento de NOx/SCR", "Reservado", "Pressão de sobrealimentação",
               "Reservado", "Sensor de gases de escape", "Filtro de particulados", "EGR / VVT"]
            : ["Catalisador", "Catalisador aquecido", "Sistema evaporativo (EVAP)", "Ar secundário",
               "Reservado", "Sonda lambda", "Aquecimento da sonda lambda", "EGR / VVT"]
        for bit in 0..<8 where names[bit] != "Reservado" {
            let mask = UInt8(1) << UInt8(bit)
            monitors.append(Monitor(name: names[bit], available: c & mask != 0, complete: d & mask == 0))
        }
        return MonitorStatus(milOn: a & 0x80 != 0, dtcCount: Int(a & 0x7F),
                             isCompressionIgnition: diesel, monitors: monitors)
    }
}

/// Quadro congelado (serviço 02): condições do motor quando uma falha foi registrada.
public struct FreezeFrame: Sendable, Codable, Equatable {

    public struct Value: Sendable, Codable, Equatable, Identifiable {
        public let pid: UInt8
        public let name: String
        public let unit: String
        public let value: PIDValue
        public var id: UInt8 { pid }

        public var formatted: String {
            PIDCatalog.definition(for: pid)?.format(value) ?? "\(value)"
        }
    }

    /// Código que originou o registro.
    public let dtc: DTC
    public let values: [Value]
}
