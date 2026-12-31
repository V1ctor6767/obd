import Foundation
import OBDCore
import SwiftUI
import UIKit

/// Chaves das preferências guardadas em UserDefaults.
enum Prefs {
    static let autoReconnect = "autoReconnect"
    static let keepAwake = "keepAwake"
    static let commandGapMs = "commandGapMs"
    static let wifiHost = "wifiHost"
    static let wifiPort = "wifiPort"
    static let slowTiming = "slowTiming"
    static let defaultCommandGapMs = 60
    static let defaultWifiHost = "192.168.0.10"
    static let defaultWifiPort = 35000
}

enum AdapterEndpoint: Equatable {
    case ble(id: UUID, name: String)
    case wifi(host: String, port: UInt16)
}

/// Estado central do app: conexão, leituras em tempo real, falhas, análise e histórico.
/// Tudo o que é exibido vem do veículo ou do que o usuário cadastrou — não há modo de demonstração.
@MainActor
final class AppModel: ObservableObject {

    enum Link: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case reconnecting(attempt: Int, of: Int)
        case failed(String)

        var isConnected: Bool { self == .connected }

        var isBusy: Bool {
            switch self {
            case .connecting, .reconnecting: return true
            default: return false
            }
        }

        var title: String {
            switch self {
            case .disconnected: return "Desconectado"
            case .connecting: return "Conectando"
            case .connected: return "Conectado"
            case .reconnecting(let attempt, let total): return "Reconectando (\(attempt)/\(total))"
            case .failed: return "Falha na conexão"
            }
        }
    }

    /// Situação da conversa com a ECU, independente da conexão com o adaptador.
    enum ECUState: Equatable {
        case unknown, responding, recovering, silent

        var label: String {
            switch self {
            case .unknown: return "—"
            case .responding: return "Respondendo"
            case .recovering: return "Sem resposta — restabelecendo a comunicação…"
            case .silent: return "Sem resposta"
            }
        }
    }

    // Conexão
    @Published private(set) var ecuState: ECUState = .unknown
    @Published private(set) var vehiclePhoto: UIImage?
    @Published private(set) var link: Link = .disconnected
    @Published private(set) var info: OBDService.ConnectionInfo?
    @Published private(set) var stats = LinkStats()
    @Published private(set) var adapterVoltage: Double?

    // Veículos
    @Published var vehicle: VehicleProfile = .corsaClassic2014() {
        didSet {
            persistVehicles()
            if oldValue.id != vehicle.id { loadVehiclePhoto() }
        }
    }
    @Published private(set) var vehicles: [VehicleProfile] = []

    // Sensores
    @Published private(set) var readings: [UInt8: SensorStatus] = [:]
    @Published private(set) var series: [UInt8: [Sample]] = [:]
    @Published var selectedPIDs: Set<UInt8> = [] { didSet { saveSelection() } }

    // Falhas
    @Published private(set) var dtcs: [DTCKind: DTCReadResult] = [:]
    @Published private(set) var monitors: MonitorStatus?
    @Published private(set) var freezeFrame: FreezeFrame?
    @Published private(set) var freezeFrameChecked = false
    @Published private(set) var isReadingFaults = false
    @Published var faultMessage: String?

    // Análise e histórico
    @Published private(set) var analysis: AnalysisReport?
    @Published private(set) var records: [DiagnosticRecord] = []

    // Computador de bordo
    /// Viagem em andamento; `nil` enquanto não há conexão.
    @Published private(set) var trip: TripStats?
    @Published private(set) var trips: [TripRecord] = []
    private var recorder: TripRecorder?
    private var tripAssumptions: [String] = []

    // Preferências
    // As telas editam estes valores com @AppStorage (mesmas chaves); aqui são apenas lidos.
    private var autoReconnect: Bool { UserDefaults.standard.object(forKey: Prefs.autoReconnect) as? Bool ?? true }
    private var keepAwake: Bool { UserDefaults.standard.object(forKey: Prefs.keepAwake) as? Bool ?? true }
    /// Pausa entre comandos, em milissegundos. Valores maiores aliviam adaptadores lentos.
    private var commandGapMs: Int { UserDefaults.standard.object(forKey: Prefs.commandGapMs) as? Int ?? Prefs.defaultCommandGapMs }
    private var slowTiming: Bool { UserDefaults.standard.bool(forKey: Prefs.slowTiming) }

    let ble = BLEManager()

    /// Sensores sempre consultados para o painel inicial, quando suportados.
    static let dashboardPIDs: [UInt8] = [PID.rpm, PID.coolantTemp, PID.speed, PID.moduleVoltage, PID.fuelLevel]
    static let defaultSelection: Set<UInt8> = [PID.rpm, PID.coolantTemp, PID.speed, PID.moduleVoltage, PID.engineLoad,
                                               PID.throttle, PID.intakePressure, PID.intakeTemp, PID.timingAdvance,
                                               PID.shortTrimB1, PID.longTrimB1, PID.fuelSystemStatus, PID.o2B1S1]
    private static let maxSamples = 600

    private var service: OBDService?
    /// Último serviço usado; mantido após a queda para consultar o registro da comunicação.
    private var logSource: OBDService?
    private var baseDirectory: URL?
    private var store: HistoryStore?
    private var pollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var lastEndpoint: AdapterEndpoint?
    private var userDisconnected = false
    private var loaded = false
    private let reconnectAttempts = 4

    var supportedPIDs: Set<UInt8> { info?.supportedPIDs ?? [] }

    var confirmedCount: Int? { dtcs[.confirmed].map { $0.codes.count } }

    // MARK: - Inicialização e persistência

    func bootstrap() async {
        guard !loaded else { return }
        loaded = true
        if let raw = UserDefaults.standard.array(forKey: "selectedPIDs") as? [Int] {
            selectedPIDs = Set(raw.compactMap { UInt8(exactly: $0) })
        } else {
            selectedPIDs = Self.defaultSelection
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("OBDScan", isDirectory: true)
        baseDirectory = directory
        store = try? HistoryStore(directory: directory)
        defer { loadVehiclePhoto() }
        guard let store else { return }
        let saved = await store.loadVehicles()
        if saved.isEmpty {
            vehicles = [vehicle]
            persistVehicles()
        } else {
            vehicles = saved
            let activeID = UserDefaults.standard.string(forKey: "activeVehicle")
            vehicle = saved.first { $0.id.uuidString == activeID } ?? saved[0]
        }
        records = await store.loadRecords()
        trips = await store.loadTrips()
    }

    private func saveSelection() {
        guard loaded else { return }
        UserDefaults.standard.set(selectedPIDs.map { Int($0) }, forKey: "selectedPIDs")
    }

    private func persistVehicles() {
        guard loaded else { return }
        if let index = vehicles.firstIndex(where: { $0.id == vehicle.id }) {
            vehicles[index] = vehicle
        } else {
            vehicles.append(vehicle)
        }
        UserDefaults.standard.set(vehicle.id.uuidString, forKey: "activeVehicle")
        let snapshot = vehicles
        Task { try? await store?.saveVehicles(snapshot) }
    }

    // MARK: - Foto do veículo

    private func photoURL(for id: UUID) -> URL? {
        baseDirectory?.appendingPathComponent("fotos", isDirectory: true).appendingPathComponent(id.uuidString + ".jpg")
    }

    private func loadVehiclePhoto() {
        guard let url = photoURL(for: vehicle.id), let data = try? Data(contentsOf: url) else {
            vehiclePhoto = nil
            return
        }
        vehiclePhoto = UIImage(data: data)
    }

    /// Guarda a foto escolhida pelo usuário para o veículo ativo (só neste aparelho).
    func setVehiclePhoto(_ data: Data) {
        guard let image = UIImage(data: data), let url = photoURL(for: vehicle.id) else { return }
        // Reduz para um tamanho suficiente para a tela inicial.
        let maxSide: CGFloat = 1400
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? jpeg.write(to: url, options: .atomic)
        vehiclePhoto = resized
    }

    func removeVehiclePhoto() {
        if let url = photoURL(for: vehicle.id) { try? FileManager.default.removeItem(at: url) }
        vehiclePhoto = nil
    }

    func addVehicle() {
        vehicle = VehicleProfile(make: "", model: "Novo veículo", year: Calendar.current.component(.year, from: Date()), engine: "", trim: "")
    }

    func select(_ profile: VehicleProfile) {
        vehicle = profile
    }

    func deleteVehicle(_ profile: VehicleProfile) {
        guard vehicles.count > 1 else { return }
        vehicles.removeAll { $0.id == profile.id }
        if vehicle.id == profile.id {
            vehicle = vehicles[0]
        } else {
            persistVehicles()
        }
    }

    // MARK: - Conexão

    func connect(to endpoint: AdapterEndpoint) async {
        await disconnect()
        userDisconnected = false
        lastEndpoint = endpoint
        link = .connecting("Abrindo conexão com o adaptador…")
        _ = await establish(endpoint)
    }

    func disconnect() async {
        await finishTrip()
        userDisconnected = true
        reconnectTask?.cancel()
        reconnectTask = nil
        pollTask?.cancel()
        pollTask = nil
        let current = service
        service = nil
        await current?.disconnect()
        info = nil
        link = .disconnected
        ecuState = .unknown
        markReadingsLost()
        updateIdleTimer()
    }

    private func makeTransport(_ endpoint: AdapterEndpoint) -> OBDTransport? {
        switch endpoint {
        case .ble(let id, _): return ble.makeTransport(for: id)
        case .wifi(let host, let port): return WiFiTransport(host: host, port: port)
        }
    }

    private func establish(_ endpoint: AdapterEndpoint) async -> Bool {
        guard let transport = makeTransport(endpoint) else {
            link = .failed("Adaptador não encontrado. Faça uma nova busca.")
            return false
        }
        var configuration = ELM327Client.Configuration()
        configuration.minCommandInterval = Double(commandGapMs) / 1000
        let candidate = OBDService(transport: transport, configuration: configuration)
        await candidate.setDisconnectHandler { [weak self, weak candidate] reason in
            guard let candidate else { return }
            Task { @MainActor [weak self] in
                self?.linkLost(from: candidate, reason: reason)
            }
        }
        do {
            let result = try await candidate.connect(slowTiming: slowTiming) { [weak self] stage in
                Task { @MainActor [weak self] in self?.stageChanged(stage) }
            }
            guard !userDisconnected else {
                await candidate.disconnect()
                return false
            }
            service = candidate
            logSource = candidate
            info = result
            link = .connected
            ecuState = .responding
            // A viagem continua a mesma numa reconexão automática.
            if recorder == nil {
                let started = TripRecorder(start: Date())
                recorder = started
                trip = started.stats
            }
            readings = [:]
            series = [:]
            dtcs = [:]
            monitors = nil
            freezeFrame = nil
            freezeFrameChecked = false
            analysis = nil
            vehicle.detectedProtocol = result.obdProtocol.displayName
            updateIdleTimer()
            startPolling(candidate)
            Task { await self.readIdentification(candidate) }
            return true
        } catch {
            logSource = candidate
            link = .failed(Self.message(error))
            return false
        }
    }

    /// Trocas brutas com o adaptador na conexão atual (ou na última), para diagnóstico.
    func trafficLog() async -> [TrafficEntry] {
        await logSource?.trafficLog() ?? []
    }

    private func stageChanged(_ stage: OBDService.Stage) {
        if case .connecting = link, stage != .ready {
            link = .connecting(stage.label)
        }
    }

    private func linkLost(from lost: OBDService, reason: String?) {
        guard lost === service else { return }
        pollTask?.cancel()
        pollTask = nil
        service = nil
        ecuState = .unknown
        markReadingsLost()
        updateIdleTimer()
        guard autoReconnect, !userDisconnected, let endpoint = lastEndpoint else {
            link = .failed("A comunicação com o adaptador foi interrompida." + (reason.map { " (\($0))" } ?? ""))
            return
        }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            for attempt in 1...self.reconnectAttempts {
                self.link = .reconnecting(attempt: attempt, of: self.reconnectAttempts)
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                if Task.isCancelled || self.userDisconnected { return }
                if await self.establish(endpoint) { return }
                if Task.isCancelled || self.userDisconnected { return }
            }
            self.link = .failed("Não foi possível reconectar ao adaptador. Verifique a ignição e o adaptador e conecte novamente.")
        }
    }

    private func markReadingsLost() {
        for pid in readings.keys {
            readings[pid] = .connectionLost
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake && link.isConnected
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func readIdentification(_ service: OBDService) async {
        adapterVoltage = await service.readAdapterVoltage()
        if let vin = await service.readVIN() {
            vehicle.vin = vin
            vehicle.vinIsFromECU = true
        }
        if let name = await service.readECUName() { vehicle.ecuName = name }
        if let calibration = await service.readCalibrationID() { vehicle.calibrationID = calibration }
    }

    // MARK: - Leitura contínua

    private func pollList() -> [UInt8] {
        let wanted = Set(Self.dashboardPIDs).union(selectedPIDs)
        return wanted.intersection(supportedPIDs).sorted()
    }

    private func startPolling(_ service: OBDService) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var cycle = 0
            while !Task.isCancelled {
                guard let self, self.service === service else { return }
                let pids = self.pollList()
                for pid in pids {
                    if Task.isCancelled { return }
                    let status = await service.readPID(pid)
                    if Task.isCancelled { return }
                    self.apply(status, to: pid)
                    if status == .connectionLost { return }
                }
                if !pids.isEmpty {
                    let failures = await service.consecutiveFailures
                    if failures == 0 {
                        self.ecuState = .responding
                    } else if failures >= min(pids.count, 5) {
                        // O adaptador responde, mas a ECU não: a sessão caiu (partida do motor,
                        // ignição desligada e religada...). Reabre o protocolo sem desconectar.
                        self.ecuState = .recovering
                        let recovered = await service.reestablishECULink()
                        if Task.isCancelled { return }
                        guard self.service === service else { return }
                        self.ecuState = recovered ? .responding : .silent
                        if !recovered {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                        }
                    }
                }
                // Luz de injeção e monitores (PID 01), para o painel acompanhar o veículo.
                if cycle % 5 == 0, self.ecuState == .responding,
                   let status = try? await service.readMonitors() {
                    self.monitors = status
                }
                cycle += 1
                if cycle % 15 == 0 {
                    self.adapterVoltage = await service.readAdapterVoltage() ?? self.adapterVoltage
                }
                self.stats = await service.linkStats()
                // Respiro entre ciclos para não saturar o adaptador nem a linha de comunicação.
                try? await Task.sleep(nanoseconds: pids.isEmpty ? 1_000_000_000 : 150_000_000)
            }
        }
    }

    private func apply(_ status: SensorStatus, to pid: UInt8) {
        readings[pid] = status
        guard let number = status.value?.number else { return }
        updateTrip(pid: pid, value: number)
        var samples = series[pid] ?? []
        samples.append(Sample(time: Date(), value: number))
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }
        series[pid] = samples
    }

    // MARK: - Computador de bordo

    private func updateTrip(pid: UInt8, value: Double) {
        guard recorder != nil else { return }
        let now = Date()
        if pid == PID.speed {
            let running = (readings[PID.rpm]?.value?.number ?? 0) > 400
            recorder?.addSpeed(value, engineRunning: running, at: now)
            // A vazão estimada acompanha o ritmo das leituras de velocidade.
            if let estimate = fuelEstimate {
                recorder?.addFuelRate(running ? estimate.litersPerHour : 0, at: now)
                tripAssumptions = estimate.assumptions
            }
            trip = recorder?.stats
        } else if pid == PID.fuelLevel {
            recorder?.addFuelLevel(value)
        }
    }

    /// Zera a viagem em andamento sem salvar.
    func resetTrip() {
        guard recorder != nil else { return }
        let fresh = TripRecorder(start: Date())
        recorder = fresh
        trip = fresh.stats
    }

    /// Salva a viagem em andamento no histórico e começa outra.
    @discardableResult
    func saveTripAndReset() async -> Bool {
        guard let stats = recorder?.stats, let store else { return false }
        let record = TripRecord(vehicleID: vehicle.id, vehicleTitle: vehicle.title, stats: stats, fuelAssumptions: tripAssumptions)
        do {
            try await store.saveTrip(record)
            trips = await store.loadTrips()
            resetTrip()
            return true
        } catch {
            return false
        }
    }

    /// Ao desconectar: guarda a viagem se ela tiver dados relevantes e encerra o registro.
    private func finishTrip() async {
        if let stats = recorder?.stats, stats.isMeaningful, let store {
            let record = TripRecord(vehicleID: vehicle.id, vehicleTitle: vehicle.title, stats: stats, fuelAssumptions: tripAssumptions)
            try? await store.saveTrip(record)
            trips = await store.loadTrips()
        }
        recorder = nil
        trip = nil
    }

    func deleteTrip(_ record: TripRecord) async {
        guard let store else { return }
        try? await store.deleteTrip(id: record.id)
        trips = await store.loadTrips()
    }

    /// Situação de um sensor para exibição. Antes de conectar não há como saber o suporte.
    func status(for pid: UInt8) -> SensorStatus? {
        guard info != nil else { return readings[pid] }
        if !supportedPIDs.contains(pid) { return .notSupported }
        return readings[pid]
    }

    func toggleSelection(_ pid: UInt8) {
        if selectedPIDs.contains(pid) {
            selectedPIDs.remove(pid)
        } else {
            selectedPIDs.insert(pid)
        }
    }

    var fuelEstimate: FuelEstimator.Estimate? {
        func value(_ pid: UInt8) -> Double? { readings[pid]?.value?.number }
        return FuelEstimator.estimate(FuelEstimator.Inputs(
            ecuFuelRate: value(0x5E), maf: value(PID.maf), map: value(PID.intakePressure), rpm: value(PID.rpm),
            intakeTempC: value(PID.intakeTemp), speed: value(PID.speed),
            displacementLiters: vehicle.displacementLiters, fuel: vehicle.fuelInUse))
    }

    // MARK: - Falhas

    func readFaults() async {
        guard let service else { return }
        isReadingFaults = true
        faultMessage = nil
        defer { isReadingFaults = false }
        do {
            for kind in DTCKind.allCases {
                dtcs[kind] = try await service.readDTCs(kind)
            }
            monitors = try await service.readMonitors()
            freezeFrame = try await service.readFreezeFrame()
            freezeFrameChecked = true
            if ecuState != .responding, dtcs.values.allSatisfy({ !$0.ecuResponded }) {
                faultMessage = "A ECU não está respondendo no momento. Confira se a ignição está ligada e aguarde o app restabelecer a comunicação antes de ler novamente."
            }
        } catch {
            faultMessage = Self.message(error)
        }
    }

    /// Só é chamado depois de o usuário confirmar no diálogo de limpeza.
    func clearFaults(confirmation: ClearConfirmation) async {
        guard let service else { return }
        isReadingFaults = true
        do {
            try await service.clearDTCs(confirmation: confirmation)
            isReadingFaults = false
            await readFaults()
            if faultMessage == nil {
                faultMessage = "Comando de limpeza aceito pela ECU. Se a causa persistir, os códigos voltarão."
            }
        } catch {
            isReadingFaults = false
            faultMessage = "A ECU não aceitou a limpeza: " + Self.message(error)
        }
    }

    // MARK: - Análise e histórico

    func runAnalysis() {
        let input = AnalysisInput(
            series: series, statuses: readings, supportedPIDs: supportedPIDs,
            confirmedDTCs: answered(.confirmed), pendingDTCs: answered(.pending),
            monitors: monitors, adapterVoltage: adapterVoltage, vehicle: vehicle)
        analysis = AnalysisEngine().analyze(input)
    }

    /// Códigos de uma leitura respondida pela ECU; `nil` se não lido ou não respondido.
    private func answered(_ kind: DTCKind) -> [DTC]? {
        guard let result = dtcs[kind], result.ecuResponded else { return nil }
        return result.codes
    }

    var canSaveDiagnostic: Bool { info != nil }

    @discardableResult
    func saveDiagnostic(notes: String) async -> Bool {
        guard let store, let info else { return false }
        let stored: [StoredReading] = PIDCatalog.all.compactMap { definition in
            guard let status = readings[definition.pid] else { return nil }
            return StoredReading(pid: definition.pid, name: definition.name, unit: definition.unit, status: status)
        }
        let record = DiagnosticRecord(
            vehicleID: vehicle.id, vehicleTitle: vehicle.title, vin: vehicle.vinIsFromECU ? vehicle.vin : nil,
            protocolName: info.obdProtocol.displayName,
            adapterDescription: "\(info.transportName) — \(info.adapterVersion)",
            transport: info.transportKind, adapterVoltage: adapterVoltage,
            confirmedDTCs: answered(.confirmed), pendingDTCs: answered(.pending), permanentDTCs: answered(.permanent),
            monitors: monitors, freezeFrame: freezeFrame, readings: stored, analysis: analysis, notes: notes)
        do {
            try await store.save(record)
            records = await store.loadRecords()
            return true
        } catch {
            return false
        }
    }

    func updateNotes(_ notes: String, for record: DiagnosticRecord) async {
        guard let store else { return }
        var updated = record
        updated.notes = notes
        try? await store.save(updated)
        records = await store.loadRecords()
    }

    func delete(_ record: DiagnosticRecord) async {
        guard let store else { return }
        try? await store.delete(id: record.id)
        records = await store.loadRecords()
    }

    func vehicleProfile(for record: DiagnosticRecord) -> VehicleProfile? {
        vehicles.first { $0.id == record.vehicleID }
    }

    /// Diagnóstico anterior do mesmo veículo, para comparação.
    func previousRecord(before record: DiagnosticRecord) -> DiagnosticRecord? {
        records.first { $0.vehicleID == record.vehicleID && $0.date < record.date }
    }
}
