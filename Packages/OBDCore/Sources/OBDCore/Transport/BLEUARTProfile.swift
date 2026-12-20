import Foundation

public struct BLECharacteristicInfo: Sendable, Equatable {
    public let uuid: String
    public let canWrite: Bool
    public let canWriteWithoutResponse: Bool
    public let canNotify: Bool

    public init(uuid: String, canWrite: Bool, canWriteWithoutResponse: Bool, canNotify: Bool) {
        self.uuid = uuid
        self.canWrite = canWrite
        self.canWriteWithoutResponse = canWriteWithoutResponse
        self.canNotify = canNotify
    }

    var writable: Bool { canWrite || canWriteWithoutResponse }
}

public struct BLEServiceInfo: Sendable, Equatable {
    public let uuid: String
    public let characteristics: [BLECharacteristicInfo]

    public init(uuid: String, characteristics: [BLECharacteristicInfo]) {
        self.uuid = uuid
        self.characteristics = characteristics
    }
}

public struct BLEUARTSelection: Sendable, Equatable {
    public let serviceUUID: String
    public let writeUUID: String
    public let notifyUUID: String
    /// `true` quando o serviço consta na lista de perfis conhecidos;
    /// `false` quando foi escolhido pela heurística (notify + write).
    public let isKnownProfile: Bool
}

/// Adaptadores ELM327 BLE não seguem um perfil padronizado: cada fabricante expõe
/// uma "serial" própria. Esta lógica escolhe as características de escrita e
/// notificação a partir do que o periférico anuncia.
public enum BLEUARTProfile {

    struct Known {
        let service: String
        let write: String
        let notify: String
    }

    /// Perfis seriais vistos em adaptadores OBD BLE. A lista não é exaustiva.
    static let known: [Known] = [
        Known(service: "FFF0", write: "FFF2", notify: "FFF1"),
        Known(service: "FFE0", write: "FFE1", notify: "FFE1"),
        Known(service: "18F0", write: "2AF1", notify: "2AF0"),
        // Nordic UART Service
        Known(service: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
              write: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E",
              notify: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"),
        // Microchip / ISSC Transparent UART
        Known(service: "49535343-FE7D-4AE5-8FA9-9FAFD205E455",
              write: "49535343-8841-43F4-A8D4-ECBE34729BB3",
              notify: "49535343-1E4D-4BD9-BA61-23C647249616")
    ]

    /// Serviços genéricos que nunca são a serial do adaptador.
    static let ignoredServices: Set<String> = ["1800", "1801", "180A", "180F"]

    public static func normalize(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        let suffix = "-0000-1000-8000-00805F9B34FB"
        if upper.count == 36, upper.hasPrefix("0000"), upper.hasSuffix(suffix) {
            return String(upper.dropFirst(4).prefix(4))
        }
        return upper
    }

    public static func select(from services: [BLEServiceInfo]) -> BLEUARTSelection? {
        for profile in known {
            guard let service = services.first(where: { normalize($0.uuid) == profile.service }) else { continue }
            let write = service.characteristics.first { normalize($0.uuid) == profile.write && $0.writable }
            let notify = service.characteristics.first { normalize($0.uuid) == profile.notify && $0.canNotify }
            if let write, let notify {
                return BLEUARTSelection(serviceUUID: service.uuid, writeUUID: write.uuid,
                                        notifyUUID: notify.uuid, isKnownProfile: true)
            }
        }
        for service in services where !ignoredServices.contains(normalize(service.uuid)) {
            let notify = service.characteristics.first { $0.canNotify }
            let write = service.characteristics.first { $0.writable && !$0.canNotify }
                ?? service.characteristics.first { $0.writable }
            if let write, let notify {
                return BLEUARTSelection(serviceUUID: service.uuid, writeUUID: write.uuid,
                                        notifyUUID: notify.uuid, isKnownProfile: false)
            }
        }
        return nil
    }

    static let nameHints = ["OBD", "ELM", "VGATE", "ICAR", "VLINK", "V-LINK", "VLINKER", "VEEPEAK",
                            "CARISTA", "KONNWEI", "VIECAR", "SCAN", "KIWI", "LELINK", "FIXD"]

    /// Indício pelo nome anunciado. Serve apenas para ordenar a lista; não garante compatibilidade.
    public static func isLikelyOBDAdapter(name: String?) -> Bool {
        guard let name = name?.uppercased(), !name.isEmpty else { return false }
        return nameHints.contains { name.contains($0) }
    }
}
