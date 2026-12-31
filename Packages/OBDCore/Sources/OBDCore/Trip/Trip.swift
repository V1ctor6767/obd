import Foundation

/// Números acumulados de uma viagem, calculados a partir das leituras da ECU.
///
/// A distância vem da integração da velocidade informada pela ECU (não é o
/// hodômetro do veículo) e o combustível vem de uma estimativa de vazão — os
/// dois são aproximações e assim devem ser apresentados.
public struct TripStats: Sendable, Codable, Equatable {
    public var startedAt: Date
    public var lastUpdate: Date
    public var distanceKm: Double = 0
    /// Tempo com o veículo em movimento.
    public var movingSeconds: Double = 0
    /// Tempo parado com o motor em funcionamento.
    public var idleSeconds: Double = 0
    public var maxSpeed: Double = 0
    /// Combustível consumido (estimativa). `nil` quando não foi possível estimar.
    public var fuelLiters: Double?
    /// Nível do tanque (PID 2F) no início e na última leitura, quando a ECU informa.
    public var fuelLevelStart: Double?
    public var fuelLevelEnd: Double?

    public init(startedAt: Date) {
        self.startedAt = startedAt
        self.lastUpdate = startedAt
    }

    /// Tempo de motor ligado: em movimento + parado.
    public var elapsedSeconds: Double { movingSeconds + idleSeconds }

    /// Velocidade média geral (inclui o tempo parado com o motor ligado).
    public var averageSpeed: Double? {
        elapsedSeconds >= 1 ? distanceKm / (elapsedSeconds / 3600) : nil
    }

    /// Velocidade média só do tempo em movimento.
    public var movingAverageSpeed: Double? {
        movingSeconds >= 1 ? distanceKm / (movingSeconds / 3600) : nil
    }

    /// Consumo médio. Só é calculado com distância e combustível suficientes para fazer sentido.
    public var kmPerLiter: Double? {
        guard let fuelLiters, fuelLiters >= 0.02, distanceKm >= 0.2 else { return nil }
        return distanceKm / fuelLiters
    }

    /// Vale a pena guardar no histórico?
    public var isMeaningful: Bool {
        distanceKm >= 0.1 || elapsedSeconds >= 120
    }
}

/// Acumula a viagem a partir das leituras de velocidade, vazão de combustível e nível do tanque.
public struct TripRecorder: Sendable {

    /// Intervalo máximo entre duas leituras para que o trecho seja contado.
    /// Acima disso houve falha de comunicação e o trecho é ignorado, em vez de inventado.
    public static let maxGap: TimeInterval = 5

    public private(set) var stats: TripStats
    private var lastSpeedTime: Date?
    private var lastSpeed = 0.0
    private var lastFuelTime: Date?
    private var lastFuelRate = 0.0

    public init(start: Date) {
        stats = TripStats(startedAt: start)
    }

    /// Registra a velocidade (km/h) lida em `time`.
    public mutating func addSpeed(_ kmh: Double, engineRunning: Bool, at time: Date) {
        defer {
            lastSpeedTime = time
            lastSpeed = kmh
            stats.lastUpdate = time
        }
        stats.maxSpeed = max(stats.maxSpeed, kmh)
        guard let previous = lastSpeedTime else { return }
        let interval = time.timeIntervalSince(previous)
        guard interval > 0, interval <= Self.maxGap else { return }
        let mean = (lastSpeed + kmh) / 2
        stats.distanceKm += mean * interval / 3600
        if mean > 0.5 {
            stats.movingSeconds += interval
        } else if engineRunning {
            stats.idleSeconds += interval
        }
    }

    /// Registra a vazão de combustível estimada (L/h) em `time`.
    public mutating func addFuelRate(_ litersPerHour: Double, at time: Date) {
        defer {
            lastFuelTime = time
            lastFuelRate = litersPerHour
        }
        guard let previous = lastFuelTime else { return }
        let interval = time.timeIntervalSince(previous)
        guard interval > 0, interval <= Self.maxGap else { return }
        stats.fuelLiters = (stats.fuelLiters ?? 0) + (lastFuelRate + litersPerHour) / 2 * interval / 3600
    }

    /// Registra o nível do tanque (%), quando a ECU informa o PID 2F.
    public mutating func addFuelLevel(_ percent: Double) {
        if stats.fuelLevelStart == nil { stats.fuelLevelStart = percent }
        stats.fuelLevelEnd = percent
    }
}

/// Viagem salva no histórico.
public struct TripRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var vehicleID: UUID
    public var vehicleTitle: String
    public var stats: TripStats
    /// Premissas da estimativa de combustível usadas nesta viagem.
    public var fuelAssumptions: [String]

    public init(id: UUID = UUID(), vehicleID: UUID, vehicleTitle: String, stats: TripStats, fuelAssumptions: [String]) {
        self.id = id
        self.vehicleID = vehicleID
        self.vehicleTitle = vehicleTitle
        self.stats = stats
        self.fuelAssumptions = fuelAssumptions
    }
}
