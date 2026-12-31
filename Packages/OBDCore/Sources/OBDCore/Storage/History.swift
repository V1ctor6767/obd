import Foundation

public struct StoredReading: Sendable, Codable, Equatable, Identifiable {
    public let pid: UInt8
    public let name: String
    public let unit: String
    public let status: SensorStatus
    public var id: UInt8 { pid }

    public init(pid: UInt8, name: String, unit: String, status: SensorStatus) {
        self.pid = pid
        self.name = name
        self.unit = unit
        self.status = status
    }

    public var formatted: String {
        guard let value = status.value else { return status.label }
        return PIDCatalog.definition(for: pid)?.format(value) ?? "\(value)"
    }
}

/// Um diagnóstico salvo: tudo o que foi lido do veículo naquele momento.
public struct DiagnosticRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var vehicleID: UUID
    public var vehicleTitle: String
    public var vin: String?
    public var protocolName: String
    public var adapterDescription: String
    public var transport: TransportKind
    public var adapterVoltage: Double?
    /// `nil` = leitura não realizada ou não respondida pela ECU.
    public var confirmedDTCs: [DTC]?
    public var pendingDTCs: [DTC]?
    public var permanentDTCs: [DTC]?
    public var monitors: MonitorStatus?
    public var freezeFrame: FreezeFrame?
    public var readings: [StoredReading]
    public var analysis: AnalysisReport?
    public var notes: String

    public init(id: UUID = UUID(), date: Date = Date(), vehicleID: UUID, vehicleTitle: String, vin: String?,
                protocolName: String, adapterDescription: String, transport: TransportKind,
                adapterVoltage: Double?, confirmedDTCs: [DTC]?, pendingDTCs: [DTC]?, permanentDTCs: [DTC]?,
                monitors: MonitorStatus?, freezeFrame: FreezeFrame?, readings: [StoredReading],
                analysis: AnalysisReport?, notes: String) {
        self.id = id
        self.date = date
        self.vehicleID = vehicleID
        self.vehicleTitle = vehicleTitle
        self.vin = vin
        self.protocolName = protocolName
        self.adapterDescription = adapterDescription
        self.transport = transport
        self.adapterVoltage = adapterVoltage
        self.confirmedDTCs = confirmedDTCs
        self.pendingDTCs = pendingDTCs
        self.permanentDTCs = permanentDTCs
        self.monitors = monitors
        self.freezeFrame = freezeFrame
        self.readings = readings
        self.analysis = analysis
        self.notes = notes
    }

    public var dtcCount: Int { (confirmedDTCs?.count ?? 0) + (pendingDTCs?.count ?? 0) }
}

/// Comparação entre dois diagnósticos do histórico.
public struct RecordComparison: Sendable, Equatable {

    public struct ReadingDelta: Sendable, Equatable, Identifiable {
        public let pid: UInt8
        public let name: String
        public let unit: String
        public let before: Double
        public let after: Double
        public var id: UInt8 { pid }
        public var delta: Double { after - before }
    }

    public let readingDeltas: [ReadingDelta]
    /// Códigos presentes só no diagnóstico mais recente.
    public let newDTCs: [DTC]
    /// Códigos presentes só no diagnóstico mais antigo.
    public let clearedDTCs: [DTC]
    public let persistingDTCs: [DTC]

    public static func compare(older: DiagnosticRecord, newer: DiagnosticRecord) -> RecordComparison {
        var deltas: [ReadingDelta] = []
        for reading in newer.readings {
            guard let after = reading.status.value?.number,
                  let before = older.readings.first(where: { $0.pid == reading.pid })?.status.value?.number else { continue }
            deltas.append(ReadingDelta(pid: reading.pid, name: reading.name, unit: reading.unit, before: before, after: after))
        }
        let oldCodes = (older.confirmedDTCs ?? []) + (older.pendingDTCs ?? [])
        let newCodes = (newer.confirmedDTCs ?? []) + (newer.pendingDTCs ?? [])
        return RecordComparison(
            readingDeltas: deltas,
            newDTCs: newCodes.filter { !oldCodes.contains($0) },
            clearedDTCs: oldCodes.filter { !newCodes.contains($0) },
            persistingDTCs: newCodes.filter { oldCodes.contains($0) })
    }
}

/// Armazenamento local em arquivos JSON. Não depende de servidor.
public actor HistoryStore {

    private let directory: URL
    private let recordsDirectory: URL
    private let tripsDirectory: URL
    private let vehiclesFile: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL) throws {
        self.directory = directory
        self.recordsDirectory = directory.appendingPathComponent("diagnosticos", isDirectory: true)
        self.tripsDirectory = directory.appendingPathComponent("viagens", isDirectory: true)
        self.vehiclesFile = directory.appendingPathComponent("veiculos.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        try FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tripsDirectory, withIntermediateDirectories: true)
    }

    public func loadVehicles() -> [VehicleProfile] {
        guard let data = try? Data(contentsOf: vehiclesFile) else { return [] }
        return (try? decoder.decode([VehicleProfile].self, from: data)) ?? []
    }

    public func saveVehicles(_ vehicles: [VehicleProfile]) throws {
        try encoder.encode(vehicles).write(to: vehiclesFile, options: .atomic)
    }

    private func file(for id: UUID) -> URL {
        recordsDirectory.appendingPathComponent(id.uuidString + ".json")
    }

    public func save(_ record: DiagnosticRecord) throws {
        try encoder.encode(record).write(to: file(for: record.id), options: .atomic)
    }

    /// Diagnósticos salvos, do mais recente para o mais antigo.
    public func loadRecords() -> [DiagnosticRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: recordsDirectory, includingPropertiesForKeys: nil)) ?? []
        let records = files.filter { $0.pathExtension == "json" }.compactMap { url -> DiagnosticRecord? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(DiagnosticRecord.self, from: data)
        }
        return records.sorted { $0.date > $1.date }
    }

    public func delete(id: UUID) throws {
        try FileManager.default.removeItem(at: file(for: id))
    }

    // MARK: Viagens

    private func tripFile(for id: UUID) -> URL {
        tripsDirectory.appendingPathComponent(id.uuidString + ".json")
    }

    public func saveTrip(_ trip: TripRecord) throws {
        try encoder.encode(trip).write(to: tripFile(for: trip.id), options: .atomic)
    }

    /// Viagens salvas, da mais recente para a mais antiga.
    public func loadTrips() -> [TripRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: tripsDirectory, includingPropertiesForKeys: nil)) ?? []
        let trips = files.filter { $0.pathExtension == "json" }.compactMap { url -> TripRecord? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(TripRecord.self, from: data)
        }
        return trips.sorted { $0.stats.startedAt > $1.stats.startedAt }
    }

    public func deleteTrip(id: UUID) throws {
        try FileManager.default.removeItem(at: tripFile(for: id))
    }
}
