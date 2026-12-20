import CoreBluetooth
import Foundation
import OBDCore

/// Procura periféricos BLE e gerencia a conexão. Todos os retornos do
/// CoreBluetooth chegam na fila principal.
final class BLEManager: NSObject, ObservableObject, CBCentralManagerDelegate {

    struct Discovered: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
        var likelyOBD: Bool
    }

    @Published private(set) var state: CBManagerState = .unknown
    @Published private(set) var devices: [Discovered] = []
    @Published private(set) var isScanning = false

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private weak var activeTransport: BLETransport?
    private var wantsScan = false

    /// Cria o gerenciador sob demanda, para o iOS só pedir permissão de Bluetooth
    /// quando o usuário abrir a tela de conexão.
    func activate() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    var stateMessage: String? {
        switch state {
        case .poweredOn: return nil
        case .poweredOff: return "O Bluetooth está desligado. Ligue-o nos Ajustes ou na Central de Controle."
        case .unauthorized: return "O app não tem permissão para usar o Bluetooth. Autorize em Ajustes > Privacidade > Bluetooth."
        case .unsupported: return "Este aparelho não oferece Bluetooth LE."
        default: return "Aguardando o Bluetooth ficar disponível…"
        }
    }

    func startScan() {
        activate()
        wantsScan = true
        guard let central, central.state == .poweredOn else { return }
        devices.removeAll()
        // Sem filtro de serviço: adaptadores OBD BLE anunciam UUIDs diferentes entre fabricantes.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
    }

    func stopScan() {
        wantsScan = false
        central?.stopScan()
        isScanning = false
    }

    /// Cria o transporte para um periférico já visto (ou conhecido do sistema, na reconexão).
    func makeTransport(for id: UUID) -> BLETransport? {
        activate()
        guard let central else { return nil }
        guard let peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return nil }
        peripherals[id] = peripheral
        return BLETransport(peripheral: peripheral, manager: self)
    }

    // Uso interno do transporte

    func connect(_ transport: BLETransport, peripheral: CBPeripheral) -> String? {
        guard let central, central.state == .poweredOn else {
            return stateMessage ?? "Bluetooth indisponível."
        }
        stopScan()
        activeTransport = transport
        central.connect(peripheral, options: nil)
        return nil
    }

    func cancel(_ peripheral: CBPeripheral) {
        central?.cancelPeripheralConnection(peripheral)
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        state = central.state
        if central.state == .poweredOn {
            if wantsScan { startScan() }
        } else {
            isScanning = false
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = peripheral.name ?? advertised, !name.isEmpty else { return }
        peripherals[peripheral.identifier] = peripheral
        let item = Discovered(id: peripheral.identifier, name: name, rssi: RSSI.intValue,
                              likelyOBD: BLEUARTProfile.isLikelyOBDAdapter(name: name))
        if let index = devices.firstIndex(where: { $0.id == item.id }) {
            devices[index] = item
        } else {
            devices.append(item)
            devices.sort { ($0.likelyOBD ? 0 : 1, -$0.rssi) < ($1.likelyOBD ? 0 : 1, -$1.rssi) }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        activeTransport?.centralDidConnect()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        activeTransport?.centralDidDisconnect(reason: error?.localizedDescription ?? "falha ao conectar")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        activeTransport?.centralDidDisconnect(reason: error?.localizedDescription)
    }
}

/// Canal serial sobre BLE. As características de escrita e notificação são
/// descobertas no próprio periférico (ver `BLEUARTProfile`).
final class BLETransport: NSObject, OBDTransport, CBPeripheralDelegate, @unchecked Sendable {

    let kind: TransportKind = .ble
    let displayName: String
    let events: AsyncStream<TransportEvent>

    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let peripheral: CBPeripheral
    private weak var manager: BLEManager?

    // Estado tocado somente na fila principal.
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var pendingServices = 0
    private var finished = false

    init(peripheral: CBPeripheral, manager: BLEManager) {
        var captured: AsyncStream<TransportEvent>.Continuation!
        self.events = AsyncStream<TransportEvent> { captured = $0 }
        self.continuation = captured
        self.peripheral = peripheral
        self.manager = manager
        self.displayName = peripheral.name ?? "Adaptador BLE"
        super.init()
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.main.async {
                guard let manager = self.manager else {
                    continuation.resume(throwing: OBDError.transport("Bluetooth indisponível."))
                    return
                }
                self.openContinuation = continuation
                self.peripheral.delegate = self
                if let problem = manager.connect(self, peripheral: self.peripheral) {
                    self.finishOpen(.failure(OBDError.transport(problem)))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                    guard self.openContinuation != nil else { return }
                    self.manager?.cancel(self.peripheral)
                    self.finishOpen(.failure(OBDError.transport("O adaptador não respondeu à conexão Bluetooth.")))
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.main.async {
                guard self.peripheral.state == .connected, let characteristic = self.writeCharacteristic else {
                    continuation.resume(throwing: OBDError.notConnected)
                    return
                }
                let type: CBCharacteristicWriteType =
                    characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
                let chunk = max(20, self.peripheral.maximumWriteValueLength(for: type))
                var offset = 0
                while offset < data.count {
                    let end = min(offset + chunk, data.count)
                    self.peripheral.writeValue(data.subdata(in: offset..<end), for: characteristic, type: type)
                    offset = end
                }
                continuation.resume()
            }
        }
    }

    func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                self.manager?.cancel(self.peripheral)
                self.finish(reason: nil, notify: false)
                continuation.resume()
            }
        }
    }

    // MARK: Chamadas do BLEManager (fila principal)

    func centralDidConnect() {
        peripheral.discoverServices(nil)
    }

    func centralDidDisconnect(reason: String?) {
        finishOpen(.failure(OBDError.transport(reason ?? "O adaptador desconectou.")))
        finish(reason: reason, notify: true)
    }

    private func finishOpen(_ result: Result<Void, Error>) {
        guard let continuation = openContinuation else { return }
        openContinuation = nil
        continuation.resume(with: result)
    }

    private func finish(reason: String?, notify: Bool) {
        guard !finished else { return }
        finished = true
        if notify { continuation.yield(.disconnected(reason)) }
        continuation.finish()
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        guard error == nil, !services.isEmpty else {
            manager?.cancel(peripheral)
            finishOpen(.failure(OBDError.transport("O dispositivo não expõe serviços BLE utilizáveis.")))
            return
        }
        pendingServices = services.count
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        pendingServices -= 1
        guard pendingServices == 0 else { return }

        let services = peripheral.services ?? []
        let described = services.map { service in
            BLEServiceInfo(uuid: service.uuid.uuidString, characteristics: (service.characteristics ?? []).map {
                BLECharacteristicInfo(uuid: $0.uuid.uuidString,
                                      canWrite: $0.properties.contains(.write),
                                      canWriteWithoutResponse: $0.properties.contains(.writeWithoutResponse),
                                      canNotify: $0.properties.contains(.notify) || $0.properties.contains(.indicate))
            })
        }
        guard let selection = BLEUARTProfile.select(from: described),
              let chosen = services.first(where: { $0.uuid.uuidString == selection.serviceUUID }),
              let write = chosen.characteristics?.first(where: { $0.uuid.uuidString == selection.writeUUID }),
              let notify = chosen.characteristics?.first(where: { $0.uuid.uuidString == selection.notifyUUID }) else {
            manager?.cancel(peripheral)
            finishOpen(.failure(OBDError.transport("Este dispositivo BLE não oferece um canal serial compatível. Pode não ser um adaptador OBD ou usar um perfil não suportado.")))
            return
        }
        writeCharacteristic = write
        notifyCharacteristic = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            manager?.cancel(peripheral)
            finishOpen(.failure(OBDError.transport("Não foi possível ativar as notificações: \(error.localizedDescription)")))
        } else {
            finishOpen(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == notifyCharacteristic, let value = characteristic.value, !value.isEmpty else { return }
        continuation.yield(.data(value))
    }
}
