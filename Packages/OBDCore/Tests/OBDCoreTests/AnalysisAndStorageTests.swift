import XCTest
@testable import OBDCore

// As séries abaixo são entradas fabricadas para exercitar as regras de análise.
// Não são leituras de veículo.

private func series(_ values: [Double], step: TimeInterval = 1, end: Date = Date(timeIntervalSince1970: 1_000_000)) -> [Sample] {
    values.enumerated().map { index, value in
        Sample(time: end.addingTimeInterval(-step * Double(values.count - 1 - index)), value: value)
    }
}

final class AnalysisEngineTests: XCTestCase {

    private let engine = AnalysisEngine()

    private func warmIdleInput(rpm: [Double]) -> AnalysisInput {
        AnalysisInput(
            series: [PID.rpm: series(rpm), PID.speed: series(Array(repeating: 0, count: rpm.count)),
                     PID.coolantTemp: series([88]), PID.longTrimB1: series([1.5]), PID.shortTrimB1: series([0.8, -0.8]),
                     PID.moduleVoltage: series([14.1])],
            supportedPIDs: [PID.rpm, PID.speed, PID.coolantTemp, PID.longTrimB1, PID.shortTrimB1, PID.moduleVoltage],
            confirmedDTCs: [], pendingDTCs: [])
    }

    func testHealthyDataProducesNoFindings() {
        let rpm = (0..<30).map { 850 + Double($0 % 3) * 10 }
        let report = engine.analyze(warmIdleInput(rpm: rpm))
        XCTAssertTrue(report.findings.isEmpty, "achados inesperados: \(report.findings.map { $0.id })")
    }

    func testEmptyInputReportsInsufficientDataAndNoConclusions() {
        let report = engine.analyze(AnalysisInput())
        XCTAssertTrue(report.findings.isEmpty, "sem dados não pode haver conclusão")
        XCTAssertFalse(report.insufficientData.isEmpty)
        XCTAssertEqual(report.sampleCount, 0)
        XCTAssertTrue(report.insufficientData.contains { $0.contains("Falhas registradas") })
    }

    func testOverheat() {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.coolantTemp] = series([110])
        XCTAssertEqual(engine.analyze(input).findings.first { $0.id == "coolant-high" }?.severity, .high)
        input.series[PID.coolantTemp] = series([118])
        XCTAssertEqual(engine.analyze(input).findings.first?.severity, .critical)
    }

    func testImplausibleCoolantIsNotReportedAsColdEngine() {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.coolantTemp] = series([-40])
        let ids = engine.analyze(input).findings.map { $0.id }
        XCTAssertTrue(ids.contains("coolant-implausible"))
        XCTAssertFalse(ids.contains("coolant-slow-warmup"))
    }

    func testSlowWarmupNeedsRuntime() {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.coolantTemp] = series([55])
        var report = engine.analyze(input)
        XCTAssertFalse(report.findings.contains { $0.id == "coolant-slow-warmup" })
        XCTAssertTrue(report.insufficientData.contains { $0.contains("PID 1F") })

        input.series[PID.runTime] = series([1500])
        report = engine.analyze(input)
        XCTAssertTrue(report.findings.contains { $0.id == "coolant-slow-warmup" })
    }

    func testLeanTrim() throws {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.longTrimB1] = series([18])
        input.series[PID.shortTrimB1] = series([6, 6, 6])
        let finding = try XCTUnwrap(engine.analyze(input).findings.first { $0.id == "fuel-trim-lean" })
        XCTAssertEqual(finding.severity, .high)
        XCTAssertFalse(finding.evidence.isEmpty)
        XCTAssertFalse(finding.nextTest.isEmpty)
    }

    func testRichTrimAndFlexNote() throws {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.longTrimB1] = series([-14])
        input.vehicle = .corsaClassic2014()
        let finding = try XCTUnwrap(engine.analyze(input).findings.first { $0.id == "fuel-trim-rich" })
        XCTAssertEqual(finding.severity, .moderate)
        XCTAssertTrue(finding.possibleCauses[0].contains("flex"))
    }

    func testTrimsNotEvaluatedOnColdEngine() {
        var input = warmIdleInput(rpm: Array(repeating: 1100, count: 30))
        input.series[PID.coolantTemp] = series([35])
        input.series[PID.longTrimB1] = series([22])
        let report = engine.analyze(input)
        XCTAssertFalse(report.findings.contains { $0.id.hasPrefix("fuel-trim") })
        XCTAssertTrue(report.insufficientData.contains { $0.contains("motor ainda frio") })
    }

    func testUnstableIdle() {
        let rpm = (0..<30).map { $0 % 2 == 0 ? 650.0 : 1050.0 }
        let report = engine.analyze(warmIdleInput(rpm: rpm))
        XCTAssertTrue(report.findings.contains { $0.id == "idle-unstable" })
    }

    func testIdleNotJudgedWhileMoving() {
        let rpm = (0..<30).map { $0 % 2 == 0 ? 1500.0 : 2600.0 }
        var input = warmIdleInput(rpm: rpm)
        input.series[PID.speed] = series(Array(repeating: 40, count: 30))
        let report = engine.analyze(input)
        XCTAssertFalse(report.findings.contains { $0.id == "idle-unstable" })
        XCTAssertTrue(report.insufficientData.contains { $0.contains("em movimento") })
    }

    func testIdleNeedsEnoughSamples() {
        let report = engine.analyze(warmIdleInput(rpm: [650, 1050, 650]))
        XCTAssertFalse(report.findings.contains { $0.id == "idle-unstable" })
        XCTAssertTrue(report.insufficientData.contains { $0.contains("Marcha lenta") })
    }

    func testVoltageRules() {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.moduleVoltage] = series([12.2])
        XCTAssertTrue(engine.analyze(input).findings.contains { $0.id == "voltage-low-running" })
        input.series[PID.moduleVoltage] = series([15.6])
        XCTAssertTrue(engine.analyze(input).findings.contains { $0.id == "voltage-high-running" })

        // Sem PID 42, usa a tensão do adaptador e diz de onde veio.
        input.series[PID.moduleVoltage] = nil
        input.adapterVoltage = 12.1
        let finding = engine.analyze(input).findings.first { $0.id == "voltage-low-running" }
        XCTAssertEqual(finding?.evidence.first?.contains("adaptador"), true)
    }

    func testDTCFindingNeverBlamesAPart() throws {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.confirmedDTCs = [DTC(code: "P0300"), DTC(code: "P1300")]
        input.pendingDTCs = [DTC(code: "P0420")]
        let finding = try XCTUnwrap(engine.analyze(input).findings.first { $0.id == "stored-dtcs" })
        XCTAssertEqual(finding.severity, .high)
        XCTAssertEqual(finding.evidence.filter { $0.contains("confirmado") }.count, 2)
        XCTAssertTrue(finding.possibleCauses[0].contains("não identifica"))
    }

    func testSilentSensorsAreInformational() throws {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.statuses = [PID.intakePressure: .noResponse, 0x10: .noResponse]
        input.supportedPIDs.insert(PID.intakePressure)
        let finding = try XCTUnwrap(engine.analyze(input).findings.first { $0.id == "silent-sensors" })
        XCTAssertEqual(finding.severity, .info)
        XCTAssertEqual(finding.evidence.count, 1, "PID não suportado não entra na lista")
        XCTAssertTrue(finding.summary.contains("não significa"))
    }

    func testFindingsAreSortedBySeverity() {
        var input = warmIdleInput(rpm: Array(repeating: 850, count: 30))
        input.series[PID.coolantTemp] = series([118])
        input.series[PID.moduleVoltage] = series([12.2])
        let severities = engine.analyze(input).findings.map { $0.severity }
        XCTAssertEqual(severities, severities.sorted(by: >))
    }
}

final class KnowledgeBaseTests: XCTestCase {

    func testKnownCodeHasAllLayers() {
        let info = DTCKnowledgeBase.info(for: DTC(code: "P0171"), vehicle: .corsaClassic2014())
        XCTAssertEqual(info.standardDescription, "Sistema muito pobre — banco 1")
        XCTAssertFalse(info.possibleCauses.isEmpty)
        XCTAssertFalse(info.checks.isEmpty)
        XCTAssertNotNil(info.vehicleNote)
    }

    func testVehicleNoteOnlyWithFlexVehicle() {
        XCTAssertNil(DTCKnowledgeBase.info(for: DTC(code: "P0171")).vehicleNote)
        let other = VehicleProfile(make: "X", model: "Y", year: 2010, engine: "", trim: "")
        XCTAssertNil(DTCKnowledgeBase.info(for: DTC(code: "P0171"), vehicle: other).vehicleNote)
    }

    func testManufacturerCodeIsNotInvented() {
        let info = DTCKnowledgeBase.info(for: DTC(code: "P1300"), vehicle: .corsaClassic2014())
        XCTAssertNil(info.standardDescription, "código de fabricante não pode receber descrição inventada")
        XCTAssertTrue(info.isManufacturerSpecific)
        XCTAssertNil(info.severity)
        XCTAssertTrue(info.possibleCauses.isEmpty)
    }

    func testUnknownGenericCodeFallsBackToSystem() {
        let info = DTCKnowledgeBase.info(for: DTC(code: "P0299"))
        XCTAssertNil(info.standardDescription)
        XCTAssertFalse(info.isManufacturerSpecific)
        XCTAssertEqual(info.system, "Medição de ar e combustível")
        XCTAssertEqual(DTCKnowledgeBase.info(for: DTC(code: "U0100")).system, "Rede de comunicação entre módulos")
    }

    func testFanAndACPressureCodes() {
        XCTAssertEqual(DTCKnowledgeBase.info(for: DTC(code: "P0532")).standardDescription,
                       "Circuito do sensor de pressão do fluido refrigerante do ar-condicionado A — sinal baixo")
        XCTAssertEqual(DTCKnowledgeBase.info(for: DTC(code: "P0695")).standardDescription,
                       "Circuito de controle do eletroventilador 3 — sinal baixo")
    }

    func testGeneratedCylinderCodes() {
        XCTAssertEqual(DTCKnowledgeBase.info(for: DTC(code: "P0303")).standardDescription, "Falha de combustão detectada — cilindro 3")
        XCTAssertEqual(DTCKnowledgeBase.info(for: DTC(code: "P0204")).standardDescription, "Circuito do injetor — cilindro 4")
    }
}

final class TripRecorderTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testConstantSpeedDistanceAndAverages() throws {
        var recorder = TripRecorder(start: start)
        for second in 0...60 {
            recorder.addSpeed(60, engineRunning: true, at: start.addingTimeInterval(Double(second)))
        }
        XCTAssertEqual(recorder.stats.distanceKm, 1.0, accuracy: 0.0001)
        XCTAssertEqual(recorder.stats.movingSeconds, 60, accuracy: 0.0001)
        XCTAssertEqual(recorder.stats.idleSeconds, 0)
        XCTAssertEqual(recorder.stats.maxSpeed, 60)
        XCTAssertEqual(try XCTUnwrap(recorder.stats.averageSpeed), 60, accuracy: 0.001)
    }

    func testIdleCountsOnlyWithEngineRunning() throws {
        var recorder = TripRecorder(start: start)
        for second in 0...30 {
            recorder.addSpeed(0, engineRunning: true, at: start.addingTimeInterval(Double(second)))
        }
        for second in 31...60 {
            recorder.addSpeed(0, engineRunning: false, at: start.addingTimeInterval(Double(second)))
        }
        XCTAssertEqual(recorder.stats.idleSeconds, 30, accuracy: 0.0001)
        XCTAssertEqual(recorder.stats.distanceKm, 0)
        XCTAssertNil(recorder.stats.movingAverageSpeed)
    }

    func testOverallAverageIncludesIdleTime() throws {
        var recorder = TripRecorder(start: start)
        for second in 0...60 {
            recorder.addSpeed(second <= 30 ? 0 : 80, engineRunning: true, at: start.addingTimeInterval(Double(second)))
        }
        let stats = recorder.stats
        XCTAssertLessThan(try XCTUnwrap(stats.averageSpeed), try XCTUnwrap(stats.movingAverageSpeed))
        XCTAssertEqual(stats.elapsedSeconds, 60, accuracy: 0.0001)
    }

    func testCommunicationGapIsNotCounted() {
        var recorder = TripRecorder(start: start)
        recorder.addSpeed(100, engineRunning: true, at: start)
        recorder.addSpeed(100, engineRunning: true, at: start.addingTimeInterval(1))
        // 10 minutos sem leitura: o trecho não pode ser inventado.
        recorder.addSpeed(100, engineRunning: true, at: start.addingTimeInterval(601))
        recorder.addSpeed(100, engineRunning: true, at: start.addingTimeInterval(602))
        XCTAssertEqual(recorder.stats.movingSeconds, 2, accuracy: 0.0001)
        XCTAssertEqual(recorder.stats.distanceKm, 100.0 * 2 / 3600, accuracy: 0.0001)
    }

    func testFuelIntegrationAndConsumption() throws {
        var recorder = TripRecorder(start: start)
        XCTAssertNil(recorder.stats.fuelLiters, "sem estimativa não há combustível")
        for second in 0...600 {
            let time = start.addingTimeInterval(Double(second))
            recorder.addSpeed(72, engineRunning: true, at: time)
            recorder.addFuelRate(6, at: time)
        }
        XCTAssertEqual(try XCTUnwrap(recorder.stats.fuelLiters), 1.0, accuracy: 0.0001)
        XCTAssertEqual(recorder.stats.distanceKm, 12.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(recorder.stats.kmPerLiter), 12.0, accuracy: 0.001)
    }

    func testConsumptionNeedsEnoughData() {
        var recorder = TripRecorder(start: start)
        recorder.addSpeed(50, engineRunning: true, at: start)
        recorder.addFuelRate(5, at: start)
        recorder.addSpeed(50, engineRunning: true, at: start.addingTimeInterval(1))
        recorder.addFuelRate(5, at: start.addingTimeInterval(1))
        XCTAssertNil(recorder.stats.kmPerLiter)
        XCTAssertFalse(recorder.stats.isMeaningful)
    }

    func testFuelLevelStartAndEnd() {
        var recorder = TripRecorder(start: start)
        recorder.addFuelLevel(62)
        recorder.addFuelLevel(61)
        recorder.addFuelLevel(58)
        XCTAssertEqual(recorder.stats.fuelLevelStart, 62)
        XCTAssertEqual(recorder.stats.fuelLevelEnd, 58)
    }
}

final class FuelEstimatorTests: XCTestCase {

    func testNoEstimateWithoutFuelKind() {
        let input = FuelEstimator.Inputs(map: 35, rpm: 900, intakeTempC: 40, speed: 0, displacementLiters: 1.0, fuel: .unknown)
        XCTAssertNil(FuelEstimator.estimate(input), "sem saber o combustível não há estimativa")
    }

    func testSpeedDensityIdleIsPlausible() throws {
        let input = FuelEstimator.Inputs(map: 35, rpm: 900, intakeTempC: 40, speed: 0, displacementLiters: 1.0, fuel: .gasoline)
        let estimate = try XCTUnwrap(FuelEstimator.estimate(input))
        XCTAssertEqual(estimate.method, .speedDensity)
        XCTAssertEqual(estimate.litersPerHour, 0.85, accuracy: 0.1)
        XCTAssertNil(estimate.kmPerLiter, "parado não há km/L")
        XCTAssertTrue(estimate.assumptions.contains { $0.contains("80%") })
    }

    func testMAFMethodAndKmPerLiter() throws {
        let input = FuelEstimator.Inputs(maf: 10, speed: 80, fuel: .gasoline)
        let estimate = try XCTUnwrap(FuelEstimator.estimate(input))
        XCTAssertEqual(estimate.method, .massAirFlow)
        XCTAssertEqual(estimate.litersPerHour, 10 / 13.2 / 750 * 3600, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(estimate.kmPerLiter), 80 / estimate.litersPerHour, accuracy: 0.0001)
    }

    func testMissingInputsGiveNil() {
        XCTAssertNil(FuelEstimator.estimate(FuelEstimator.Inputs(map: 35, rpm: 900, fuel: .ethanol)))
    }
}

final class HistoryAndReportTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("obdcore-tests-" + UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func record(date: Date, rpm: Double, confirmed: [String], notes: String = "") -> DiagnosticRecord {
        let vehicle = VehicleProfile.corsaClassic2014()
        return DiagnosticRecord(
            date: date, vehicleID: vehicle.id, vehicleTitle: vehicle.title, vin: nil,
            protocolName: OBDProtocol.kwpFast.displayName, adapterDescription: "ELM327 v1.5 (SIMULADO)", transport: .simulated,
            adapterVoltage: 12.4, confirmedDTCs: confirmed.map { DTC(code: $0) }, pendingDTCs: [], permanentDTCs: nil,
            monitors: MonitorStatus.decode([0x81, 0x07, 0x61, 0x01]),
            freezeFrame: nil,
            readings: [StoredReading(pid: 0x0C, name: "Rotação do motor", unit: "rpm", status: .available(.number(rpm))),
                       StoredReading(pid: 0x10, name: "Fluxo de massa de ar (MAF)", unit: "g/s", status: .notSupported)],
            analysis: AnalysisReport(generatedAt: date, findings: [], insufficientData: ["exemplo"], sampleCount: 3),
            notes: notes)
    }

    func testSaveLoadDeleteRecords() async throws {
        let store = try HistoryStore(directory: directory)
        let older = record(date: Date(timeIntervalSince1970: 1_700_000_000), rpm: 850, confirmed: ["P0171"])
        let newer = record(date: Date(timeIntervalSince1970: 1_700_100_000), rpm: 900, confirmed: [], notes: "após limpeza do corpo de borboleta")
        try await store.save(older)
        try await store.save(newer)

        let loaded = await store.loadRecords()
        XCTAssertEqual(loaded.map { $0.id }, [newer.id, older.id], "mais recente primeiro")
        XCTAssertEqual(loaded[0], newer)
        XCTAssertEqual(loaded[1], older)

        // Persistência entre instâncias.
        let reopened = try HistoryStore(directory: directory)
        let again = await reopened.loadRecords()
        XCTAssertEqual(again.count, 2)

        try await reopened.delete(id: older.id)
        let remaining = await reopened.loadRecords()
        XCTAssertEqual(remaining.map { $0.id }, [newer.id])
    }

    func testTripsRoundTrip() async throws {
        let store = try HistoryStore(directory: directory)
        var first = TripStats(startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        first.distanceKm = 12.5
        first.movingSeconds = 900
        first.fuelLiters = 1.1
        var second = TripStats(startedAt: Date(timeIntervalSince1970: 1_700_100_000))
        second.distanceKm = 3
        let vehicle = VehicleProfile.corsaClassic2014()
        let older = TripRecord(vehicleID: vehicle.id, vehicleTitle: vehicle.title, stats: first, fuelAssumptions: ["premissa"])
        let newer = TripRecord(vehicleID: vehicle.id, vehicleTitle: vehicle.title, stats: second, fuelAssumptions: [])
        try await store.saveTrip(older)
        try await store.saveTrip(newer)
        let loaded = await store.loadTrips()
        XCTAssertEqual(loaded, [newer, older])
        try await store.deleteTrip(id: newer.id)
        let remaining = await store.loadTrips()
        XCTAssertEqual(remaining, [older])
        // Diagnósticos e viagens ficam em pastas separadas.
        let records = await store.loadRecords()
        XCTAssertTrue(records.isEmpty)
    }

    func testFuelLevelCodes() {
        for code in ["P0460", "P0461", "P0462", "P0463", "P0464"] {
            let info = DTCKnowledgeBase.info(for: DTC(code: code))
            XCTAssertNotNil(info.standardDescription, code)
            XCTAssertTrue(info.system.contains("boia"), code)
        }
    }

    func testVehiclesRoundTrip() async throws {
        let store = try HistoryStore(directory: directory)
        let empty = await store.loadVehicles()
        XCTAssertTrue(empty.isEmpty)
        var vehicle = VehicleProfile.corsaClassic2014()
        vehicle.vin = "9BGTESTE000000001"
        vehicle.vinIsFromECU = true
        try await store.saveVehicles([vehicle])
        let loaded = await store.loadVehicles()
        XCTAssertEqual(loaded, [vehicle])
    }

    func testComparison() {
        let older = record(date: Date(timeIntervalSince1970: 1), rpm: 850, confirmed: ["P0171", "P0300"])
        let newer = record(date: Date(timeIntervalSince1970: 2), rpm: 900, confirmed: ["P0300", "P0420"])
        let comparison = RecordComparison.compare(older: older, newer: newer)
        XCTAssertEqual(comparison.readingDeltas.count, 1, "leituras sem valor numérico ficam de fora")
        XCTAssertEqual(comparison.readingDeltas[0].delta, 50)
        XCTAssertEqual(comparison.newDTCs.map { $0.code }, ["P0420"])
        XCTAssertEqual(comparison.clearedDTCs.map { $0.code }, ["P0171"])
        XCTAssertEqual(comparison.persistingDTCs.map { $0.code }, ["P0300"])
    }

    func testReportContent() {
        let vehicle = VehicleProfile.corsaClassic2014()
        let item = record(date: Date(timeIntervalSince1970: 1_700_000_000), rpm: 850, confirmed: ["P0171", "P1300"], notes: "falha ao acelerar")
        let text = ReportBuilder.plainText(for: item, vehicle: vehicle)
        XCTAssertTrue(text.contains("Chevrolet"))
        XCTAssertTrue(text.contains("VIN: não informado pela ECU"))
        XCTAssertTrue(text.contains("P0171: Sistema muito pobre"))
        XCTAssertTrue(text.contains("P1300: código definido pelo fabricante"))
        XCTAssertTrue(text.contains("Permanentes: leitura não realizada"))
        XCTAssertTrue(text.contains("Rotação do motor: 850 rpm"))
        XCTAssertTrue(text.contains("Fluxo de massa de ar (MAF): Não suportado"))
        XCTAssertTrue(text.contains("falha ao acelerar"))
        XCTAssertTrue(text.contains("Dados insuficientes — exemplo"))
        XCTAssertTrue(text.contains(ReportBuilder.disclaimer))

        let sections = ReportBuilder.sections(for: item, vehicle: vehicle)
        XCTAssertEqual(sections.first?.title, "Identificação")
        XCTAssertEqual(sections.last?.title, "Aviso")
    }
}
