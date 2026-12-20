import Foundation
@testable import OBDCore

// ============================================================================
//  DADOS SIMULADOS — USO EXCLUSIVO EM TESTES AUTOMATIZADOS
//
//  Este arquivo pertence ao alvo de testes e não é compilado no aplicativo.
//  Ele imita um adaptador ELM327 ligado a uma ECU fictícia. Nenhum valor daqui
//  representa um veículo real nem confirma compatibilidade com qualquer modelo.
// ============================================================================

struct SimulatedECU {
    /// Código de protocolo do ELM327 ("5" = KWP fast init, "6" = CAN 11 bit/500k).
    var protocolCode: Character = "5"
    /// `false` imita ignição desligada: o adaptador responde, a ECU não.
    var ignitionOn = true
    /// Bytes de dados por PID do serviço 01.
    var pidData: [UInt8: [UInt8]] = [:]
    var confirmedDTCs: [(UInt8, UInt8)] = []
    var pendingDTCs: [(UInt8, UInt8)] = []
    /// `nil` = a ECU não responde ao serviço 0A.
    var permanentDTCs: [(UInt8, UInt8)]? = nil
    var freezeFrameDTC: (UInt8, UInt8)? = nil
    var freezeFrameData: [UInt8: [UInt8]] = [:]
    var vin: String? = nil

    var isCAN: Bool { "6789".contains(protocolCode) }

    /// ECU fictícia com um conjunto típico de PIDs. Valores arbitrários de teste.
    static func sample(protocolCode: Character = "5") -> SimulatedECU {
        var ecu = SimulatedECU()
        ecu.protocolCode = protocolCode
        ecu.pidData = [
            0x01: [0x00, 0x07, 0x65, 0x00],
            0x03: [0x02, 0x00],
            0x04: [0x40],
            0x05: [0x7B],          // 83 °C
            0x06: [0x82],
            0x07: [0x85],
            0x0B: [0x23],          // 35 kPa
            0x0C: [0x0D, 0x48],    // 850 rpm
            0x0D: [0x00],
            0x0E: [0x90],
            0x0F: [0x46],          // 30 °C
            0x11: [0x26],
            0x14: [0x5A, 0xFF],
            0x42: [0x36, 0xB0]     // 14,0 V
        ]
        return ecu
    }
}

final class SimulatedELM327Transport: OBDTransport, @unchecked Sendable {
    let kind: TransportKind = .simulated
    let displayName = "ELM327 SIMULADO (testes)"
    let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let lock = NSLock()

    private var _ecu: SimulatedECU
    private var _silent = false
    private var _rawOverride: String?
    private var _failOpen = false
    private var _autoSearchFails = false
    private var _sessionDown = false
    private var _log: [String] = []
    private var isOpen = false
    private var echo = true
    private var spaces = true
    private var forcedProtocol: Character?
    private var searched = false

    init(ecu: SimulatedECU = .sample()) {
        var captured: AsyncStream<TransportEvent>.Continuation!
        self.events = AsyncStream<TransportEvent> { captured = $0 }
        self.continuation = captured
        self._ecu = ecu
    }

    // Controles usados pelos testes

    var ecu: SimulatedECU {
        get { lock.lock(); defer { lock.unlock() }; return _ecu }
        set { lock.lock(); _ecu = newValue; lock.unlock() }
    }
    /// O adaptador deixa de responder (provoca tempo esgotado).
    var silent: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _silent }
        set { lock.lock(); _silent = newValue; lock.unlock() }
    }
    /// Texto devolvido no lugar da resposta a pedidos OBD (para testar respostas inválidas).
    var rawOverride: String? {
        get { lock.lock(); defer { lock.unlock() }; return _rawOverride }
        set { lock.lock(); _rawOverride = newValue; lock.unlock() }
    }
    var failOpen: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failOpen }
        set { lock.lock(); _failOpen = newValue; lock.unlock() }
    }
    /// A busca automática de protocolo (ATSP0) não encontra a ECU; só a seleção manual funciona.
    var autoSearchFails: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _autoSearchFails }
        set { lock.lock(); _autoSearchFails = newValue; lock.unlock() }
    }
    /// Imita a sessão com a ECU encerrada (ex.: após a partida do motor): os pedidos
    /// OBD recebem "NO DATA" até o adaptador fechar o protocolo (ATPC) e reiniciá-lo.
    var sessionDown: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _sessionDown }
        set { lock.lock(); _sessionDown = newValue; lock.unlock() }
    }
    /// Comandos recebidos, na ordem.
    var log: [String] {
        lock.lock(); defer { lock.unlock() }; return _log
    }

    /// Imita a queda da conexão com o adaptador.
    func dropConnection() {
        lock.withLock { isOpen = false }
        continuation.yield(.disconnected("queda simulada"))
        continuation.finish()
    }

    // OBDTransport

    func open() async throws {
        if failOpen { throw OBDError.transport("falha simulada ao abrir") }
        lock.withLock { isOpen = true }
    }

    func close() async {
        lock.withLock { isOpen = false }
        continuation.finish()
    }

    func write(_ data: Data) async throws {
        let command = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let reply: String? = lock.withLock {
            guard isOpen else { return nil }
            _log.append(command)
            if _silent { return "" }
            return respond(to: command)
        }
        guard let reply else { throw OBDError.notConnected }
        guard !reply.isEmpty else { return }
        // Entrega em dois pedaços para exercitar a remontagem da resposta.
        let bytes = Array(reply.utf8)
        let middle = bytes.count / 2
        continuation.yield(.data(Data(bytes[..<middle])))
        continuation.yield(.data(Data(bytes[middle...])))
    }

    // Emulação

    private func frame(_ body: String, command: String) -> String {
        (echo ? command + "\r" : "") + body + "\r\r>"
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: spaces ? " " : "")
    }

    /// No CAN, respostas com mais de 7 bytes saem no formato multi-frame do ELM327.
    private func canLines(_ bytes: [UInt8]) -> String {
        guard bytes.count > 7 else { return hex(bytes) }
        var lines = [String(format: "%03X", bytes.count)]
        var rest = bytes[...]
        var sequence = 0
        while !rest.isEmpty {
            let take = sequence == 0 ? 6 : 7
            lines.append(String(format: "%X: ", sequence % 16) + hex(Array(rest.prefix(take))))
            rest = rest.dropFirst(take)
            sequence += 1
        }
        return lines.joined(separator: "\r")
    }

    private func respond(to command: String) -> String {
        if command.hasPrefix("AT") {
            return frame(at(String(command.dropFirst(2))), command: command)
        }
        if let raw = _rawOverride { return frame(raw, command: command) }
        guard let bytes = ELMResponseParser.hexBytes(command), let mode = bytes.first else {
            return frame("?", command: command)
        }
        guard _ecu.ignitionOn else { return frame("UNABLE TO CONNECT", command: command) }
        if _sessionDown { return frame("NO DATA", command: command) }
        if let forced = forcedProtocol, forced != _ecu.protocolCode {
            return frame("UNABLE TO CONNECT", command: command)
        }
        if forcedProtocol == nil, _autoSearchFails {
            return frame("SEARCHING...\rUNABLE TO CONNECT", command: command)
        }
        var body = obd(mode: mode, args: Array(bytes.dropFirst()))
        if !searched, forcedProtocol == nil {
            searched = true
            body = "SEARCHING...\r" + body
        }
        return frame(body, command: command)
    }

    private func at(_ command: String) -> String {
        switch command {
        case "Z":
            echo = true; spaces = true; forcedProtocol = nil; searched = false
            return "\rELM327 v1.5 (SIMULADO)"
        case "I": return "ELM327 v1.5 (SIMULADO)"
        case "E0": echo = false; return "OK"
        case "E1": echo = true; return "OK"
        case "S0": spaces = false; return "OK"
        case "S1": spaces = true; return "OK"
        case "PC": _sessionDown = false; searched = false; return "OK"
        case "DPN": return (forcedProtocol == nil ? "A" : "") + String(_ecu.protocolCode)
        case "RV": return "12.4V"
        default:
            if command.hasPrefix("SP"), let code = command.last {
                forcedProtocol = code == "0" ? nil : code
                return "OK"
            }
            return "OK"
        }
    }

    private func bitmap(base: UInt8) -> [UInt8] {
        var out: [UInt8] = [0, 0, 0, 0]
        let pids = _ecu.pidData.keys
        for bit in 0..<31 {
            let pid = Int(base) + bit + 1
            if pid <= 0xFF, pids.contains(UInt8(pid)) { out[bit / 8] |= UInt8(0x80) >> UInt8(bit % 8) }
        }
        if pids.contains(where: { Int($0) > Int(base) + 0x20 }) { out[3] |= 0x01 }
        return out
    }

    private func dtcLines(service: UInt8, codes: [(UInt8, UInt8)]) -> String {
        let flat = codes.flatMap { [$0.0, $0.1] }
        if _ecu.isCAN {
            return canLines([service, UInt8(codes.count)] + flat)
        }
        var padded = flat
        while padded.isEmpty || padded.count % 6 != 0 { padded.append(0) }
        return stride(from: 0, to: padded.count, by: 6)
            .map { hex([service] + Array(padded[$0..<$0 + 6])) }
            .joined(separator: "\r")
    }

    private func obd(mode: UInt8, args: [UInt8]) -> String {
        switch mode {
        case 0x01:
            guard let pid = args.first else { return "?" }
            if pid % 0x20 == 0 {
                if pid != 0, !_ecu.pidData.keys.contains(where: { $0 > pid }) { return "NO DATA" }
                return hex([0x41, pid] + bitmap(base: pid))
            }
            guard let data = _ecu.pidData[pid] else { return "NO DATA" }
            return hex([0x41, pid] + data)
        case 0x02:
            guard args.count >= 2, let dtc = _ecu.freezeFrameDTC else { return "NO DATA" }
            if args[0] == 0x02 { return hex([0x42, 0x02, args[1], dtc.0, dtc.1]) }
            guard let data = _ecu.freezeFrameData[args[0]] else { return "NO DATA" }
            return hex([0x42, args[0], args[1]] + data)
        case 0x03: return dtcLines(service: 0x43, codes: _ecu.confirmedDTCs)
        case 0x07: return dtcLines(service: 0x47, codes: _ecu.pendingDTCs)
        case 0x0A:
            guard let codes = _ecu.permanentDTCs else { return "NO DATA" }
            return dtcLines(service: 0x4A, codes: codes)
        case 0x04:
            _ecu.confirmedDTCs = []
            _ecu.pendingDTCs = []
            _ecu.freezeFrameDTC = nil
            _ecu.freezeFrameData = [:]
            return hex([0x44])
        case 0x09:
            guard args.first == 0x02, let vin = _ecu.vin else { return "NO DATA" }
            let chars = Array(vin.utf8)
            if _ecu.isCAN { return canLines([0x49, 0x02, 0x01] + chars) }
            let padded = [0, 0, 0] + chars
            return stride(from: 0, to: padded.count, by: 4).enumerated()
                .map { index, start in hex([0x49, 0x02, UInt8(index + 1)] + Array(padded[start..<min(start + 4, padded.count)])) }
                .joined(separator: "\r")
        default:
            return "NO DATA"
        }
    }
}
