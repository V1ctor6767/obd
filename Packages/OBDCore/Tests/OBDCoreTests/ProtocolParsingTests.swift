import XCTest
@testable import OBDCore

final class ELMResponseParserTests: XCTestCase {

    func testSingleLineWithAndWithoutSpaces() throws {
        XCTAssertEqual(try ELMResponseParser.messages(from: ["41 0C 1A F8"]), [[0x41, 0x0C, 0x1A, 0xF8]])
        XCTAssertEqual(try ELMResponseParser.messages(from: ["410C1AF8"]), [[0x41, 0x0C, 0x1A, 0xF8]])
    }

    func testSearchingLineIsIgnored() throws {
        let messages = try ELMResponseParser.messages(from: ["SEARCHING...", "41 00 BE 3E B8 11"])
        XCTAssertEqual(messages, [[0x41, 0x00, 0xBE, 0x3E, 0xB8, 0x11]])
    }

    func testSeveralMessages() throws {
        let messages = try ELMResponseParser.messages(from: ["43 01 33 00 00 00 00", "43 03 00 00 00 00 00"])
        XCTAssertEqual(messages.count, 2)
    }

    func testCANMultiFrame() throws {
        let lines = ["014", "0: 49 02 01 39 42 47", "1: 53 55 31 39 46 30 45", "2: 42 31 32 33 34 35 36"]
        let messages = try ELMResponseParser.messages(from: lines)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].count, 0x14)
        XCTAssertEqual(Array(messages[0].prefix(3)), [0x49, 0x02, 0x01])
    }

    func testAdapterErrors() {
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["NO DATA"])) {
            XCTAssertEqual($0 as? OBDError, .noData)
        }
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["SEARCHING...", "UNABLE TO CONNECT"])) {
            XCTAssertEqual($0 as? OBDError, .unableToConnect)
        }
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["BUS INIT: ...ERROR"])) {
            XCTAssertEqual($0 as? OBDError, .unableToConnect)
        }
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["?"])) {
            XCTAssertEqual($0 as? OBDError, .unknownCommand)
        }
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["CAN ERROR"])) {
            XCTAssertEqual($0 as? OBDError, .adapterError("CANERROR"))
        }
    }

    func testGarbageIsInvalid() {
        XCTAssertThrowsError(try ELMResponseParser.messages(from: ["XYZ", "41 0"])) { error in
            guard case .invalidResponse = error as? OBDError else { return XCTFail("esperava invalidResponse, veio \(error)") }
        }
        XCTAssertThrowsError(try ELMResponseParser.messages(from: [])) { error in
            guard case .invalidResponse = error as? OBDError else { return XCTFail("esperava invalidResponse") }
        }
    }

    func testProtocolFromELM() {
        XCTAssertEqual(OBDProtocol.fromELM("A5"), .kwpFast)
        XCTAssertEqual(OBDProtocol.fromELM("3"), .iso9141)
        XCTAssertEqual(OBDProtocol.fromELM("A6"), .can11b500)
        XCTAssertEqual(OBDProtocol.fromELM("A"), .j1939)
        XCTAssertEqual(OBDProtocol.fromELM("0"), .unknown)
        XCTAssertTrue(OBDProtocol.can11b500.isCAN)
        XCTAssertFalse(OBDProtocol.kwpFast.isCAN)
    }
}

final class PIDDecodingTests: XCTestCase {

    private func number(_ pid: UInt8, _ data: [UInt8]) -> Double? {
        PIDCatalog.definition(for: pid)?.decode(data)?.number
    }

    func testRPM() {
        XCTAssertEqual(number(0x0C, [0x1A, 0xF8]), 1726)
        XCTAssertEqual(number(0x0C, [0x00, 0x00]), 0)
        XCTAssertNil(number(0x0C, [0x1A]), "dados curtos não podem virar valor")
    }

    func testTemperatures() {
        XCTAssertEqual(number(0x05, [0x7B]), 83)
        XCTAssertEqual(number(0x05, [0x00]), -40)
        XCTAssertEqual(number(0x0F, [0x46]), 30)
    }

    func testSpeedLoadThrottle() {
        XCTAssertEqual(number(0x0D, [0x50]), 80)
        XCTAssertEqual(number(0x04, [0xFF]), 100)
        XCTAssertEqual(number(0x11, [0x00]), 0)
    }

    func testFuelTrims() throws {
        XCTAssertEqual(number(0x06, [0x80]), 0)
        XCTAssertEqual(try XCTUnwrap(number(0x07, [0x90])), 12.5, accuracy: 0.001)
        XCTAssertEqual(number(0x07, [0x00]), -100)
    }

    func testTimingMapMafVoltage() throws {
        XCTAssertEqual(number(0x0E, [0x90]), 8)
        XCTAssertEqual(number(0x0B, [0x23]), 35)
        XCTAssertEqual(try XCTUnwrap(number(0x10, [0x01, 0xF4])), 5.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(number(0x42, [0x36, 0xB0])), 14.0, accuracy: 0.001)
    }

    func testOxygenSensorAndLambda() throws {
        XCTAssertEqual(try XCTUnwrap(number(0x14, [0x5A, 0xFF])), 0.45, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(number(0x44, [0x80, 0x00])), 1.0, accuracy: 0.001)
    }

    func testFuelSystemStatusText() {
        let value = PIDCatalog.definition(for: 0x03)?.decode([0x02, 0x00])
        guard case .text(let text)? = value else { return XCTFail("esperava texto") }
        XCTAssertTrue(text.contains("Malha fechada"))
    }

    func testFormatting() {
        let rpm = PIDCatalog.definition(for: 0x0C)!
        XCTAssertEqual(rpm.format(.number(850)), "850 rpm")
    }
}

final class DTCTests: XCTestCase {

    func testDecodeLetters() {
        XCTAssertEqual(DTC(byte1: 0x01, byte2: 0x33)?.code, "P0133")
        XCTAssertEqual(DTC(byte1: 0x13, byte2: 0x00)?.code, "P1300")
        XCTAssertEqual(DTC(byte1: 0x41, byte2: 0x23)?.code, "C0123")
        XCTAssertEqual(DTC(byte1: 0x90, byte2: 0x10)?.code, "B1010")
        XCTAssertEqual(DTC(byte1: 0xC1, byte2: 0x00)?.code, "U0100")
        XCTAssertEqual(DTC(byte1: 0x0A, byte2: 0x0F)?.code, "P0A0F")
        XCTAssertNil(DTC(byte1: 0, byte2: 0))
    }

    func testManufacturerSpecific() {
        XCTAssertTrue(DTC(code: "P1300").isManufacturerSpecific)
        XCTAssertFalse(DTC(code: "P0300").isManufacturerSpecific)
        XCTAssertTrue(DTC(code: "U1000").isManufacturerSpecific)
    }

    func testParseNonCAN() {
        let codes = DTC.parse(messages: [[0x43, 0x01, 0x33, 0x03, 0x00, 0x00, 0x00], [0x43, 0x01, 0x71, 0x00, 0x00, 0x00, 0x00]])
        XCTAssertEqual(codes.map { $0.code }, ["P0133", "P0300", "P0171"])
    }

    func testParseCANWithCountByte() {
        XCTAssertEqual(DTC.parse(messages: [[0x43, 0x02, 0x01, 0x33, 0x03, 0x00]]).map { $0.code }, ["P0133", "P0300"])
        XCTAssertEqual(DTC.parse(messages: [[0x43, 0x00]]), [])
    }

    func testParseEmptyNonCAN() {
        XCTAssertEqual(DTC.parse(messages: [[0x43, 0, 0, 0, 0, 0, 0]]), [])
    }
}

final class MonitorTests: XCTestCase {

    func testDecodeSparkIgnition() throws {
        // MIL acesa, 2 códigos; catalisador, sonda e aquecimento disponíveis; catalisador não concluído.
        let status = try XCTUnwrap(MonitorStatus.decode([0x82, 0x07, 0x61, 0x01]))
        XCTAssertTrue(status.milOn)
        XCTAssertEqual(status.dtcCount, 2)
        XCTAssertFalse(status.isCompressionIgnition)
        let catalyst = try XCTUnwrap(status.monitors.first { $0.name == "Catalisador" })
        XCTAssertTrue(catalyst.available)
        XCTAssertFalse(catalyst.complete)
        let oxygen = try XCTUnwrap(status.monitors.first { $0.name == "Sonda lambda" })
        XCTAssertTrue(oxygen.available)
        XCTAssertTrue(oxygen.complete)
        let egr = try XCTUnwrap(status.monitors.first { $0.name == "EGR / VVT" })
        XCTAssertFalse(egr.available)
        XCTAssertEqual(status.supportedMonitors.count, 6)
    }

    func testShortDataIsRejected() {
        XCTAssertNil(MonitorStatus.decode([0x00, 0x07]))
    }
}

final class BLEProfileTests: XCTestCase {

    private func characteristic(_ uuid: String, write: Bool = false, noResponse: Bool = false, notify: Bool = false) -> BLECharacteristicInfo {
        BLECharacteristicInfo(uuid: uuid, canWrite: write, canWriteWithoutResponse: noResponse, canNotify: notify)
    }

    func testKnownFFF0Profile() {
        let services = [
            BLEServiceInfo(uuid: "180A", characteristics: [characteristic("2A29")]),
            BLEServiceInfo(uuid: "FFF0", characteristics: [characteristic("FFF1", notify: true), characteristic("FFF2", write: true, noResponse: true)])
        ]
        let selection = BLEUARTProfile.select(from: services)
        XCTAssertEqual(selection?.writeUUID, "FFF2")
        XCTAssertEqual(selection?.notifyUUID, "FFF1")
        XCTAssertEqual(selection?.isKnownProfile, true)
    }

    func testSingleCharacteristicFFE1() {
        let services = [BLEServiceInfo(uuid: "0000ffe0-0000-1000-8000-00805f9b34fb",
                                       characteristics: [characteristic("0000FFE1-0000-1000-8000-00805F9B34FB", noResponse: true, notify: true)])]
        let selection = BLEUARTProfile.select(from: services)
        XCTAssertEqual(selection?.writeUUID, selection?.notifyUUID)
        XCTAssertEqual(selection?.isKnownProfile, true)
    }

    func testUnknownServiceFallsBackToHeuristic() {
        let services = [
            BLEServiceInfo(uuid: "1800", characteristics: [characteristic("2A00", write: true, notify: true)]),
            BLEServiceInfo(uuid: "ABCD", characteristics: [characteristic("AB01", notify: true), characteristic("AB02", write: true)])
        ]
        let selection = BLEUARTProfile.select(from: services)
        XCTAssertEqual(selection?.serviceUUID, "ABCD")
        XCTAssertEqual(selection?.writeUUID, "AB02")
        XCTAssertEqual(selection?.isKnownProfile, false)
    }

    func testNoSerialService() {
        let services = [BLEServiceInfo(uuid: "180F", characteristics: [characteristic("2A19", notify: true)])]
        XCTAssertNil(BLEUARTProfile.select(from: services))
    }

    func testNameHints() {
        XCTAssertTrue(BLEUARTProfile.isLikelyOBDAdapter(name: "OBDII"))
        XCTAssertTrue(BLEUARTProfile.isLikelyOBDAdapter(name: "IOS-Vlink"))
        XCTAssertFalse(BLEUARTProfile.isLikelyOBDAdapter(name: "Fone do João"))
        XCTAssertFalse(BLEUARTProfile.isLikelyOBDAdapter(name: nil))
    }
}
