import Foundation

public enum PIDCategory: String, Codable, Sendable, CaseIterable {
    case engine, fuel, electrical, other

    public var label: String {
        switch self {
        case .engine: return "Motor"
        case .fuel: return "Combustível"
        case .electrical: return "Sistema elétrico"
        case .other: return "Outros"
        }
    }
}

public enum PIDValue: Equatable, Sendable, Codable {
    case number(Double)
    case text(String)

    public var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// Situação de um sensor. O app nunca substitui um dado ausente por um valor fictício.
public enum SensorStatus: Equatable, Sendable, Codable {
    case available(PIDValue)
    /// A ECU informou que não fornece este PID.
    case notSupported
    /// O PID consta como suportado, mas a ECU não respondeu desta vez.
    case noResponse
    /// Chegou uma resposta que não pôde ser interpretada.
    case invalid
    case connectionLost

    public var label: String {
        switch self {
        case .available: return "Disponível"
        case .notSupported: return "Não suportado"
        case .noResponse: return "Sem resposta"
        case .invalid: return "Resposta inválida"
        case .connectionLost: return "Comunicação interrompida"
        }
    }

    public var value: PIDValue? {
        if case .available(let value) = self { return value }
        return nil
    }
}

/// Definição de um PID padronizado (SAE J1979 / ISO 15031-5), serviço 01.
public struct PIDDefinition: Sendable, Identifiable {
    public let pid: UInt8
    public let name: String
    public let shortName: String
    public let unit: String
    public let category: PIDCategory
    public let byteCount: Int
    public let displayRange: ClosedRange<Double>?
    public let fractionDigits: Int
    private let decoder: @Sendable ([UInt8]) -> PIDValue?

    public var id: UInt8 { pid }
    public var hexCode: String { String(format: "%02X", pid) }

    init(pid: UInt8, name: String, shortName: String, unit: String, category: PIDCategory,
         byteCount: Int, displayRange: ClosedRange<Double>?, fractionDigits: Int,
         decoder: @escaping @Sendable ([UInt8]) -> PIDValue?) {
        self.pid = pid
        self.name = name
        self.shortName = shortName
        self.unit = unit
        self.category = category
        self.byteCount = byteCount
        self.displayRange = displayRange
        self.fractionDigits = fractionDigits
        self.decoder = decoder
    }

    /// `data` são os bytes após o modo e o PID.
    public func decode(_ data: [UInt8]) -> PIDValue? {
        guard data.count >= byteCount else { return nil }
        return decoder(data)
    }

    public func format(_ value: PIDValue) -> String {
        switch value {
        case .text(let text): return text
        case .number(let number):
            let text = String(format: "%.\(fractionDigits)f", number)
            return unit.isEmpty ? text : "\(text) \(unit)"
        }
    }
}

public enum PID {
    public static let fuelSystemStatus: UInt8 = 0x03
    public static let engineLoad: UInt8 = 0x04
    public static let coolantTemp: UInt8 = 0x05
    public static let shortTrimB1: UInt8 = 0x06
    public static let longTrimB1: UInt8 = 0x07
    public static let intakePressure: UInt8 = 0x0B
    public static let rpm: UInt8 = 0x0C
    public static let speed: UInt8 = 0x0D
    public static let timingAdvance: UInt8 = 0x0E
    public static let intakeTemp: UInt8 = 0x0F
    public static let maf: UInt8 = 0x10
    public static let throttle: UInt8 = 0x11
    public static let o2B1S1: UInt8 = 0x14
    public static let runTime: UInt8 = 0x1F
    public static let fuelLevel: UInt8 = 0x2F
    public static let barometric: UInt8 = 0x33
    public static let moduleVoltage: UInt8 = 0x42
    public static let commandedLambda: UInt8 = 0x44
}

public enum PIDCatalog {

    public static let all: [PIDDefinition] = build()

    private static let index: [UInt8: PIDDefinition] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) })

    public static func definition(for pid: UInt8) -> PIDDefinition? { index[pid] }

    private static func num(_ pid: UInt8, _ name: String, _ short: String, _ unit: String,
                            _ category: PIDCategory, _ bytes: Int, _ range: ClosedRange<Double>?,
                            _ digits: Int, _ formula: @escaping @Sendable ([Double]) -> Double) -> PIDDefinition {
        PIDDefinition(pid: pid, name: name, shortName: short, unit: unit, category: category,
                      byteCount: bytes, displayRange: range, fractionDigits: digits) { data in
            .number(formula(data.map { Double($0) }))
        }
    }

    private static func text(_ pid: UInt8, _ name: String, _ short: String, _ category: PIDCategory,
                             _ formula: @escaping @Sendable (UInt8) -> String) -> PIDDefinition {
        PIDDefinition(pid: pid, name: name, shortName: short, unit: "", category: category,
                      byteCount: 1, displayRange: nil, fractionDigits: 0) { data in
            .text(formula(data[0]))
        }
    }

    static func fuelSystemText(_ value: UInt8) -> String {
        switch value {
        case 0x00: return "Sem informação (motor desligado)"
        case 0x01: return "Malha aberta — condições para malha fechada ainda não atingidas"
        case 0x02: return "Malha fechada — usando a sonda lambda"
        case 0x04: return "Malha aberta — carga do motor ou corte em desaceleração"
        case 0x08: return "Malha aberta — falha no sistema"
        case 0x10: return "Malha fechada — com falha em ao menos uma sonda"
        default: return String(format: "Valor não padronizado (0x%02X)", value)
        }
    }

    static func obdStandardText(_ value: UInt8) -> String {
        switch value {
        case 1: return "OBD-II (CARB)"
        case 2: return "OBD (EPA)"
        case 3: return "OBD e OBD-II"
        case 4: return "OBD-I"
        case 5: return "Não compatível com OBD"
        case 6: return "EOBD"
        case 7: return "EOBD e OBD-II"
        case 28: return "OBDBr-1"
        case 29: return "OBDBr-2"
        default: return "Código \(value)"
        }
    }

    static func fuelTypeText(_ value: UInt8) -> String {
        switch value {
        case 0: return "Não informado"
        case 1: return "Gasolina"
        case 2: return "Metanol"
        case 3: return "Etanol"
        case 4: return "Diesel"
        case 5: return "GLP"
        case 6: return "GNV"
        default: return "Código \(value)"
        }
    }

    private static func build() -> [PIDDefinition] {
        var list: [PIDDefinition] = [
            // Motor
            num(0x0C, "Rotação do motor", "RPM", "rpm", .engine, 2, 0...7000, 0) { ($0[0] * 256 + $0[1]) / 4 },
            num(0x0D, "Velocidade do veículo", "Velocidade", "km/h", .engine, 1, 0...200, 0) { $0[0] },
            num(0x05, "Temperatura do líquido de arrefecimento", "Temp. motor", "°C", .engine, 1, -40...130, 0) { $0[0] - 40 },
            num(0x0F, "Temperatura do ar de admissão", "Temp. admissão", "°C", .engine, 1, -40...100, 0) { $0[0] - 40 },
            num(0x04, "Carga calculada do motor", "Carga", "%", .engine, 1, 0...100, 1) { $0[0] * 100 / 255 },
            num(0x11, "Posição da borboleta", "Borboleta", "%", .engine, 1, 0...100, 1) { $0[0] * 100 / 255 },
            num(0x45, "Posição relativa da borboleta", "Borboleta rel.", "%", .engine, 1, 0...100, 1) { $0[0] * 100 / 255 },
            num(0x0E, "Avanço de ignição", "Avanço", "°", .engine, 1, -64...64, 1) { $0[0] / 2 - 64 },
            num(0x0B, "Pressão absoluta do coletor (MAP)", "MAP", "kPa", .engine, 1, 0...255, 0) { $0[0] },
            num(0x10, "Fluxo de massa de ar (MAF)", "MAF", "g/s", .engine, 2, 0...200, 2) { ($0[0] * 256 + $0[1]) / 100 },
            num(0x33, "Pressão atmosférica", "Barômetro", "kPa", .engine, 1, 0...255, 0) { $0[0] },
            num(0x43, "Carga absoluta", "Carga abs.", "%", .engine, 2, 0...100, 1) { ($0[0] * 256 + $0[1]) * 100 / 255 },
            num(0x1F, "Tempo desde a partida", "Tempo ligado", "s", .engine, 2, nil, 0) { $0[0] * 256 + $0[1] },
            num(0x5C, "Temperatura do óleo do motor", "Temp. óleo", "°C", .engine, 1, -40...160, 0) { $0[0] - 40 },
            num(0x46, "Temperatura do ar ambiente", "Temp. ambiente", "°C", .engine, 1, -40...60, 0) { $0[0] - 40 },

            // Combustível
            text(0x03, "Status do sistema de combustível", "Sist. combustível", .fuel) { fuelSystemText($0) },
            num(0x06, "Correção de combustível de curto prazo (STFT) — banco 1", "STFT B1", "%", .fuel, 1, -30...30, 1) { ($0[0] - 128) * 100 / 128 },
            num(0x07, "Correção de combustível de longo prazo (LTFT) — banco 1", "LTFT B1", "%", .fuel, 1, -30...30, 1) { ($0[0] - 128) * 100 / 128 },
            num(0x08, "Correção de curto prazo (STFT) — banco 2", "STFT B2", "%", .fuel, 1, -30...30, 1) { ($0[0] - 128) * 100 / 128 },
            num(0x09, "Correção de longo prazo (LTFT) — banco 2", "LTFT B2", "%", .fuel, 1, -30...30, 1) { ($0[0] - 128) * 100 / 128 },
            num(0x2F, "Nível de combustível", "Nível", "%", .fuel, 1, 0...100, 0) { $0[0] * 100 / 255 },
            num(0x0A, "Pressão de combustível", "Pressão comb.", "kPa", .fuel, 1, 0...765, 0) { $0[0] * 3 },
            num(0x44, "Lambda comandado", "Lambda cmd.", "λ", .fuel, 2, 0.5...1.5, 3) { ($0[0] * 256 + $0[1]) / 32768 },
            num(0x24, "Sonda 1 (banda larga) — lambda", "Lambda S1", "λ", .fuel, 4, 0.5...1.5, 3) { ($0[0] * 256 + $0[1]) / 32768 },
            num(0x34, "Sonda 1 (banda larga, corrente) — lambda", "Lambda S1", "λ", .fuel, 4, 0.5...1.5, 3) { ($0[0] * 256 + $0[1]) / 32768 },
            num(0x52, "Percentual de etanol no combustível", "Etanol", "%", .fuel, 1, 0...100, 0) { $0[0] * 100 / 255 },
            num(0x5E, "Consumo informado pela ECU", "Consumo ECU", "L/h", .fuel, 2, 0...50, 2) { ($0[0] * 256 + $0[1]) / 20 },
            text(0x51, "Tipo de combustível informado pela ECU", "Combustível", .fuel) { fuelTypeText($0) },

            // Sistema elétrico
            num(0x42, "Tensão do módulo de controle (ECU)", "Tensão ECU", "V", .electrical, 2, 8...16, 2) { ($0[0] * 256 + $0[1]) / 1000 },

            // Outros
            text(0x1C, "Padrão OBD atendido", "Padrão OBD", .other) { obdStandardText($0) },
            num(0x21, "Distância percorrida com a luz de falha acesa", "Dist. c/ MIL", "km", .other, 2, nil, 0) { $0[0] * 256 + $0[1] },
            num(0x31, "Distância desde a limpeza das falhas", "Dist. pós-limpeza", "km", .other, 2, nil, 0) { $0[0] * 256 + $0[1] },
            num(0x30, "Ciclos de aquecimento desde a limpeza das falhas", "Aquecimentos", "", .other, 1, nil, 0) { $0[0] }
        ]

        // Sondas lambda convencionais (tensão). PIDs 0x14...0x1B, disposição do PID 0x13.
        for offset in 0..<8 {
            let bank = offset / 4 + 1
            let sensor = offset % 4 + 1
            list.append(num(UInt8(0x14 + offset), "Sonda lambda — banco \(bank), sensor \(sensor) (tensão)",
                            "Sonda B\(bank)S\(sensor)", "V", .fuel, 2, 0...1.275, 3) { $0[0] / 200 })
        }
        return list
    }
}
