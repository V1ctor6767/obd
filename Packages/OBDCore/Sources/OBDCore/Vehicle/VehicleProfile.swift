import Foundation

public enum FuelKind: String, Codable, Sendable, CaseIterable {
    /// Combustível em uso não informado. Nenhuma estimativa de consumo é feita.
    case unknown
    case gasoline
    case ethanol

    public var label: String {
        switch self {
        case .unknown: return "Não informado"
        case .gasoline: return "Gasolina comum (com etanol anidro)"
        case .ethanol: return "Etanol hidratado"
        }
    }
}

/// Dados do veículo. Os campos de catálogo são informados pelo usuário; os campos
/// `vin`, `detectedProtocol`, `ecuName` e `calibrationID` só são preenchidos com o
/// que a ECU ou o adaptador responderem.
public struct VehicleProfile: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var make: String
    public var model: String
    public var year: Int
    public var engine: String
    public var trim: String
    public var displacementLiters: Double?
    public var isFlexFuel: Bool
    /// Combustível atualmente no tanque, informado pelo usuário.
    public var fuelInUse: FuelKind
    public var userNotes: String

    public var vin: String?
    public var vinIsFromECU: Bool
    public var detectedProtocol: String?
    public var ecuName: String?
    public var calibrationID: String?

    public init(id: UUID = UUID(), make: String, model: String, year: Int, engine: String, trim: String,
                displacementLiters: Double? = nil, isFlexFuel: Bool = false, fuelInUse: FuelKind = .unknown,
                userNotes: String = "", vin: String? = nil, vinIsFromECU: Bool = false,
                detectedProtocol: String? = nil, ecuName: String? = nil, calibrationID: String? = nil) {
        self.id = id
        self.make = make
        self.model = model
        self.year = year
        self.engine = engine
        self.trim = trim
        self.displacementLiters = displacementLiters
        self.isFlexFuel = isFlexFuel
        self.fuelInUse = fuelInUse
        self.userNotes = userNotes
        self.vin = vin
        self.vinIsFromECU = vinIsFromECU
        self.detectedProtocol = detectedProtocol
        self.ecuName = ecuName
        self.calibrationID = calibrationID
    }

    public var title: String { "\(make) \(model) \(year)" }

    /// Perfil inicial do veículo prioritário. São dados de catálogo, editáveis nas
    /// Configurações — confira com o documento do veículo. Nada aqui foi lido da ECU.
    public static func corsaClassic2014() -> VehicleProfile {
        VehicleProfile(make: "Chevrolet", model: "Classic (Corsa Classic)", year: 2014,
                       engine: "1.0 VHCE Flexpower 8V", trim: "LS (básica)",
                       displacementLiters: 1.0, isFlexFuel: true, fuelInUse: .unknown,
                       userNotes: "Dados de catálogo pré-preenchidos. Confira com o documento do veículo.")
    }
}

/// Estimativa de consumo a partir dos dados da ECU. É sempre uma estimativa:
/// as premissas usadas acompanham o resultado.
public enum FuelEstimator {

    public enum Method: String, Sendable {
        case ecuFuelRate, massAirFlow, speedDensity
    }

    public struct Estimate: Sendable, Equatable {
        public let litersPerHour: Double
        /// `nil` com o veículo parado.
        public let kmPerLiter: Double?
        public let method: Method
        public let assumptions: [String]
    }

    public struct Inputs: Sendable {
        public var ecuFuelRate: Double?
        public var maf: Double?
        public var map: Double?
        public var rpm: Double?
        public var intakeTempC: Double?
        public var speed: Double?
        public var displacementLiters: Double?
        public var fuel: FuelKind

        public init(ecuFuelRate: Double? = nil, maf: Double? = nil, map: Double? = nil, rpm: Double? = nil,
                    intakeTempC: Double? = nil, speed: Double? = nil, displacementLiters: Double? = nil,
                    fuel: FuelKind = .unknown) {
            self.ecuFuelRate = ecuFuelRate
            self.maf = maf
            self.map = map
            self.rpm = rpm
            self.intakeTempC = intakeTempC
            self.speed = speed
            self.displacementLiters = displacementLiters
            self.fuel = fuel
        }
    }

    /// Eficiência volumétrica presumida no método speed-density.
    static let assumedVolumetricEfficiency = 0.80

    static func stoichAndDensity(_ fuel: FuelKind) -> (afr: Double, gramsPerLiter: Double, label: String)? {
        switch fuel {
        case .unknown: return nil
        case .gasoline: return (13.2, 750, "gasolina com etanol anidro: relação ar/combustível ≈ 13,2 e densidade ≈ 0,75 kg/L")
        case .ethanol: return (9.0, 810, "etanol hidratado: relação ar/combustível ≈ 9,0 e densidade ≈ 0,81 kg/L")
        }
    }

    /// Devolve `nil` quando não há dados suficientes.
    public static func estimate(_ input: Inputs) -> Estimate? {
        func kmPerLiter(_ litersPerHour: Double) -> Double? {
            guard let speed = input.speed, speed >= 3, litersPerHour > 0 else { return nil }
            return speed / litersPerHour
        }

        if let rate = input.ecuFuelRate {
            return Estimate(litersPerHour: rate, kmPerLiter: kmPerLiter(rate), method: .ecuFuelRate,
                            assumptions: ["Vazão de combustível informada pela própria ECU (PID 5E)."])
        }
        guard let fuel = stoichAndDensity(input.fuel) else { return nil }

        if let maf = input.maf {
            let rate = maf / fuel.afr / fuel.gramsPerLiter * 3600
            return Estimate(litersPerHour: rate, kmPerLiter: kmPerLiter(rate), method: .massAirFlow,
                            assumptions: ["Calculado pelo fluxo de ar (MAF).", "Mistura considerada estequiométrica.", "Premissa de " + fuel.label + "."])
        }
        guard let map = input.map, let rpm = input.rpm, let iat = input.intakeTempC,
              let displacement = input.displacementLiters, displacement > 0 else { return nil }
        let kelvin = iat + 273.15
        guard kelvin > 0 else { return nil }
        // Massa de ar (g/s) = MAP(kPa) · cilindrada(L) · EV · rpm / (120 · R · T), R = 0,28705 kJ/(kg·K)
        let air = map * displacement * assumedVolumetricEfficiency * rpm / (120 * 0.28705 * kelvin)
        let rate = air / fuel.afr / fuel.gramsPerLiter * 3600
        return Estimate(litersPerHour: rate, kmPerLiter: kmPerLiter(rate), method: .speedDensity,
                        assumptions: ["Calculado por MAP, rotação e temperatura do ar (o veículo não informa MAF).",
                                      "Eficiência volumétrica presumida de 80% — o valor real varia com rotação e carga.",
                                      "Mistura considerada estequiométrica.",
                                      "Premissa de " + fuel.label + ".",
                                      "Use como referência aproximada, não como medição."])
    }
}
