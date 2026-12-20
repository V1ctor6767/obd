import XCTest
@testable import OBDCore

/// Testes de ponta a ponta do serviço OBD contra o adaptador SIMULADO.
/// Validam a lógica do app; não validam compatibilidade com veículo real.
final class OBDServiceTests: XCTestCase {

    private func fastConfig() -> ELM327Client.Configuration {
        var config = ELM327Client.Configuration()
        config.minCommandInterval = 0
        config.defaultTimeout = 0.3
        return config
    }

    private func connected(_ ecu: SimulatedECU = .sample()) async throws -> (OBDService, SimulatedELM327Transport, OBDService.ConnectionInfo) {
        let transport = SimulatedELM327Transport(ecu: ecu)
        let service = OBDService(transport: transport, configuration: fastConfig())
        let info = try await service.connect()
        return (service, transport, info)
    }

    // MARK: Conexão e protocolo

    func testConnectDetectsKWPAutomatically() async throws {
        let (_, transport, info) = try await connected(.sample(protocolCode: "5"))
        XCTAssertEqual(info.obdProtocol, .kwpFast)
        XCTAssertTrue(info.protocolAutoDetected)
        XCTAssertTrue(info.adapterVersion.hasPrefix("ELM327"))
        XCTAssertEqual(info.transportKind, .simulated)
        XCTAssertEqual(Array(transport.log.prefix(2)), ["ATZ", "ATE0"])
    }

    func testConnectDetectsCAN() async throws {
        let (_, _, info) = try await connected(.sample(protocolCode: "6"))
        XCTAssertEqual(info.obdProtocol, .can11b500)
    }

    func testConnectDetectsISO9141() async throws {
        let (_, _, info) = try await connected(.sample(protocolCode: "3"))
        XCTAssertEqual(info.obdProtocol, .iso9141)
    }

    func testManualProtocolSearchWhenAutoFails() async throws {
        let transport = SimulatedELM327Transport(ecu: .sample(protocolCode: "5"))
        transport.autoSearchFails = true
        let service = OBDService(transport: transport, configuration: fastConfig())
        let info = try await service.connect()
        XCTAssertEqual(info.obdProtocol, .kwpFast)
        XCTAssertFalse(info.protocolAutoDetected)
        XCTAssertTrue(transport.log.contains("ATSP5"))
    }

    func testIgnitionOffReportsUnableToConnect() async {
        var ecu = SimulatedECU.sample()
        ecu.ignitionOn = false
        let service = OBDService(transport: SimulatedELM327Transport(ecu: ecu), configuration: fastConfig())
        do {
            _ = try await service.connect()
            XCTFail("deveria falhar")
        } catch {
            XCTAssertEqual(error as? OBDError, .unableToConnect)
        }
    }

    func testTransportOpenFailure() async {
        let transport = SimulatedELM327Transport()
        transport.failOpen = true
        let service = OBDService(transport: transport, configuration: fastConfig())
        do {
            _ = try await service.connect()
            XCTFail("deveria falhar")
        } catch {
            guard case .transport = error as? OBDError else { return XCTFail("esperava erro de transporte, veio \(error)") }
        }
    }

    func testSupportedPIDsComeFromECU() async throws {
        let (_, _, info) = try await connected()
        XCTAssertTrue(info.supportedPIDs.contains(0x0C))
        XCTAssertTrue(info.supportedPIDs.contains(0x05))
        XCTAssertTrue(info.supportedPIDs.contains(0x42), "PIDs acima de 0x20 exigem ler os mapas seguintes")
        XCTAssertFalse(info.supportedPIDs.contains(0x10), "a ECU simulada não tem MAF")
        XCTAssertFalse(info.supportedPIDs.contains(0x2F))
    }

    // MARK: Sensores

    func testReadRPMTemperatureSpeed() async throws {
        let (service, _, _) = try await connected()
        let rpm = await service.readPID(0x0C)
        let temp = await service.readPID(0x05)
        let speed = await service.readPID(0x0D)
        XCTAssertEqual(rpm, .available(.number(850)))
        XCTAssertEqual(temp, .available(.number(83)))
        XCTAssertEqual(speed, .available(.number(0)))
    }

    func testReadOtherPIDs() async throws {
        let (service, _, _) = try await connected(.sample(protocolCode: "6"))
        let map = await service.readPID(0x0B)
        let voltage = await service.readPID(0x42)
        XCTAssertEqual(map, .available(.number(35)))
        XCTAssertEqual(voltage.value?.number ?? 0, 14.0, accuracy: 0.001)
        let fuelSystem = await service.readPID(0x03)
        guard case .available(.text) = fuelSystem else { return XCTFail("esperava texto") }
    }

    func testUnsupportedPIDIsNotQueriedNorInvented() async throws {
        let (service, transport, _) = try await connected()
        let before = transport.log.count
        let maf = await service.readPID(0x10)
        XCTAssertEqual(maf, .notSupported)
        XCTAssertEqual(transport.log.count, before, "PID não suportado não deve ser enviado à ECU")
    }

    func testSupportedPIDWithoutAnswerIsNoResponse() async throws {
        let (service, transport, _) = try await connected()
        var ecu = transport.ecu
        ecu.pidData[0x0C] = nil
        transport.ecu = ecu
        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .noResponse)
    }

    func testTimeoutIsNoResponse() async throws {
        let (service, transport, _) = try await connected()
        transport.silent = true
        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .noResponse)
        let stats = await service.linkStats()
        XCTAssertEqual(stats.timeouts, 1)

        transport.silent = false
        let again = await service.readPID(0x0C)
        XCTAssertEqual(again, .available(.number(850)), "deve recuperar após um tempo esgotado")
    }

    func testInvalidAnswerIsFlagged() async throws {
        let (service, transport, _) = try await connected()
        transport.rawOverride = "41 0C ZZ"
        let garbage = await service.readPID(0x0C)
        XCTAssertEqual(garbage, .invalid)

        // Resposta bem formada, mas de outro PID: não pode ser aceita como RPM.
        transport.rawOverride = "41 05 7B"
        let mismatched = await service.readPID(0x0C)
        XCTAssertEqual(mismatched, .invalid)

        // Resposta curta demais para o PID.
        transport.rawOverride = "41 0C 1A"
        let short = await service.readPID(0x0C)
        XCTAssertEqual(short, .invalid)
    }

    // MARK: Falhas

    func testReadConfirmedAndPendingKWP() async throws {
        var ecu = SimulatedECU.sample(protocolCode: "5")
        ecu.confirmedDTCs = [(0x01, 0x33), (0x03, 0x00), (0x01, 0x71), (0x13, 0x00)]
        ecu.pendingDTCs = [(0x04, 0x20)]
        let (service, _, _) = try await connected(ecu)

        let confirmed = try await service.readDTCs(.confirmed)
        XCTAssertTrue(confirmed.ecuResponded)
        XCTAssertEqual(confirmed.codes.map { $0.code }, ["P0133", "P0300", "P0171", "P1300"])

        let pending = try await service.readDTCs(.pending)
        XCTAssertEqual(pending.codes.map { $0.code }, ["P0420"])
    }

    func testReadDTCsCANIncludingMultiFrame() async throws {
        var ecu = SimulatedECU.sample(protocolCode: "6")
        ecu.confirmedDTCs = [(0x01, 0x33), (0x03, 0x00), (0x01, 0x71), (0xC1, 0x00)]
        let (service, _, _) = try await connected(ecu)
        let confirmed = try await service.readDTCs(.confirmed)
        XCTAssertEqual(confirmed.codes.map { $0.code }, ["P0133", "P0300", "P0171", "U0100"])
    }

    func testNoCodes() async throws {
        let (service, _, _) = try await connected()
        let confirmed = try await service.readDTCs(.confirmed)
        XCTAssertTrue(confirmed.ecuResponded)
        XCTAssertTrue(confirmed.codes.isEmpty)
    }

    func testPermanentNotSupportedIsReportedAsNoAnswer() async throws {
        let (service, _, _) = try await connected()
        let permanent = try await service.readDTCs(.permanent)
        XCTAssertFalse(permanent.ecuResponded, "sem resposta não pode ser apresentado como 'nenhum código'")
    }

    func testClearRequiresConfirmationAndClears() async throws {
        var ecu = SimulatedECU.sample()
        ecu.confirmedDTCs = [(0x01, 0x33)]
        let (service, transport, _) = try await connected(ecu)
        XCTAssertFalse(transport.log.contains("04"), "a conexão nunca apaga falhas por conta própria")

        _ = try await service.readDTCs(.confirmed)
        _ = try await service.readFreezeFrame()
        _ = await service.readVIN()
        XCTAssertFalse(transport.log.contains("04"))

        try await service.clearDTCs(confirmation: ClearConfirmation(userConfirmedAt: Date()))
        XCTAssertTrue(transport.log.contains("04"))
        let after = try await service.readDTCs(.confirmed)
        XCTAssertTrue(after.codes.isEmpty)
    }

    // MARK: Freeze frame, monitores, identificação

    func testFreezeFrame() async throws {
        var ecu = SimulatedECU.sample()
        ecu.freezeFrameDTC = (0x01, 0x71)
        ecu.freezeFrameData = [0x0C: [0x0B, 0xB8], 0x05: [0x78], 0x0D: [0x28], 0x04: [0x80], 0x06: [0x94], 0x07: [0x99]]
        let (service, _, _) = try await connected(ecu)

        let frame = try await service.readFreezeFrame()
        let unwrapped = try XCTUnwrap(frame)
        XCTAssertEqual(unwrapped.dtc.code, "P0171")
        XCTAssertEqual(unwrapped.values.first { $0.pid == 0x0C }?.value, .number(750))
        XCTAssertEqual(unwrapped.values.first { $0.pid == 0x05 }?.value, .number(80))
        XCTAssertEqual(unwrapped.values.first { $0.pid == 0x0D }?.value, .number(40))
        XCTAssertNil(unwrapped.values.first { $0.pid == 0x0B }, "PID ausente no quadro não pode aparecer")
    }

    func testNoFreezeFrame() async throws {
        let (service, _, _) = try await connected()
        let frame = try await service.readFreezeFrame()
        XCTAssertNil(frame)
    }

    func testMonitors() async throws {
        let (service, _, _) = try await connected()
        let monitors = try await service.readMonitors()
        XCTAssertEqual(monitors?.milOn, false)
        XCTAssertEqual(monitors?.dtcCount, 0)
    }

    func testVINOverKWPAndCAN() async throws {
        // VIN fictício, apenas para o teste.
        let vin = "9BGTESTE000000001"
        for code in ["5", "6"] as [Character] {
            var ecu = SimulatedECU.sample(protocolCode: code)
            ecu.vin = vin
            let (service, _, _) = try await connected(ecu)
            let read = await service.readVIN()
            XCTAssertEqual(read, vin, "protocolo \(code)")
        }
    }

    func testVINUnavailableIsNil() async throws {
        let (service, _, _) = try await connected()
        let vin = await service.readVIN()
        XCTAssertNil(vin)
    }

    func testAdapterVoltage() async throws {
        let (service, _, _) = try await connected()
        let voltage = await service.readAdapterVoltage()
        XCTAssertEqual(voltage ?? 0, 12.4, accuracy: 0.001)
    }

    // MARK: Perda de conexão e reconexão

    func testConnectionLossIsReportedAndReconnectWorks() async throws {
        let (service, transport, _) = try await connected()
        let lost = expectation(description: "aviso de perda de conexão")
        await service.setDisconnectHandler { _ in lost.fulfill() }

        transport.dropConnection()
        await fulfillment(of: [lost], timeout: 2)

        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .connectionLost)

        // Reconexão: novo transporte, novo serviço.
        let (again, _, info) = try await connected()
        XCTAssertEqual(info.obdProtocol, .kwpFast)
        let value = await again.readPID(0x0C)
        XCTAssertEqual(value, .available(.number(850)))
    }

    func testDropDuringCommandFailsPendingRead() async throws {
        let (service, transport, _) = try await connected()
        transport.silent = true
        async let pending = service.readPID(0x0C)
        try await Task.sleep(nanoseconds: 50_000_000)
        transport.dropConnection()
        let result = await pending
        XCTAssertTrue(result == .connectionLost || result == .noResponse)
    }

    func testUserDisconnectDoesNotFireLossHandler() async throws {
        let (service, _, _) = try await connected()
        let fired = expectation(description: "não deve disparar")
        fired.isInverted = true
        await service.setDisconnectHandler { _ in fired.fulfill() }
        await service.disconnect()
        await fulfillment(of: [fired], timeout: 0.3)
        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .connectionLost)
    }

    func testConcurrentReadsAreSerialized() async throws {
        let (service, _, _) = try await connected()
        async let a = service.readPID(0x0C)
        async let b = service.readPID(0x05)
        async let c = service.readPID(0x0B)
        let results = await [a, b, c]
        XCTAssertEqual(results, [.available(.number(850)), .available(.number(83)), .available(.number(35))])
    }

    // MARK: Sessão com a ECU perdida (adaptador continua conectado)

    func testECUSessionLossIsDetectedAndRecovered() async throws {
        let (service, transport, _) = try await connected()
        transport.sessionDown = true
        for _ in 0..<3 {
            let rpm = await service.readPID(0x0C)
            XCTAssertEqual(rpm, .noResponse)
        }
        let failures = await service.consecutiveFailures
        XCTAssertEqual(failures, 3)

        let ok = await service.reestablishECULink()
        XCTAssertTrue(ok)
        XCTAssertTrue(transport.log.contains("ATPC"))
        let after = await service.consecutiveFailures
        XCTAssertEqual(after, 0)
        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .available(.number(850)))
        let proto = await service.obdProtocol
        XCTAssertEqual(proto, .kwpFast)
    }

    func testRecoveryFailsWhileIgnitionOffThenSucceedsWithSlowTiming() async throws {
        let (service, transport, _) = try await connected()
        var ecu = transport.ecu
        ecu.ignitionOn = false
        transport.ecu = ecu

        let silent = await service.readPID(0x0C)
        XCTAssertEqual(silent, .noResponse, "ECU calada com adaptador vivo é 'sem resposta', não 'inválida'")
        let first = await service.reestablishECULink()
        XCTAssertFalse(first)

        ecu.ignitionOn = true
        transport.ecu = ecu
        let second = await service.reestablishECULink()
        XCTAssertTrue(second)
        let slow = await service.slowTiming
        XCTAssertTrue(slow, "a segunda tentativa seguida usa temporização conservadora")
        XCTAssertTrue(transport.log.contains("ATAT0"))
        XCTAssertTrue(transport.log.contains("ATST64"))
        let rpm = await service.readPID(0x0C)
        XCTAssertEqual(rpm, .available(.number(850)))
    }

    func testSlowTimingOnConnect() async throws {
        let transport = SimulatedELM327Transport()
        let service = OBDService(transport: transport, configuration: fastConfig())
        _ = try await service.connect(slowTiming: true)
        XCTAssertTrue(transport.log.contains("ATST64"))
        XCTAssertFalse(transport.log.contains("ATAT1"))
    }

    func testTrafficLogKeepsRawExchanges() async throws {
        let (service, transport, _) = try await connected()
        _ = await service.readPID(0x0C)
        transport.silent = true
        _ = await service.readPID(0x05)
        let log = await service.trafficLog()
        XCTAssertEqual(log.first?.command, "ATZ")
        XCTAssertTrue(log.contains { $0.command == "010C" && $0.response.contains("410C0D48") })
        XCTAssertEqual(log.last?.command, "0105")
        XCTAssertTrue(log.last?.response.hasPrefix("‹") ?? false)
    }

    func testLinkQuality() {
        var stats = LinkStats()
        XCTAssertEqual(stats.quality, .unknown)
        stats.commandsSent = 100
        stats.averageRoundTrip = 0.1
        XCTAssertEqual(stats.quality, .good)
        stats.timeouts = 5
        XCTAssertEqual(stats.quality, .fair)
        stats.timeouts = 30
        XCTAssertEqual(stats.quality, .poor)
    }
}
