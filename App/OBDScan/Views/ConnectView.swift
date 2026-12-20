import OBDCore
import SwiftUI

struct ConnectView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ConnectContent(ble: model.ble) { dismiss() }
    }
}

private struct ConnectContent: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var ble: BLEManager
    let close: () -> Void

    @AppStorage(Prefs.wifiHost) private var wifiHost = Prefs.defaultWifiHost
    @AppStorage(Prefs.wifiPort) private var wifiPort = Prefs.defaultWifiPort
    @State private var mode = 0

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if model.info == nil || !model.link.isConnected {
                    Section {
                        Picker("Tipo de adaptador", selection: $mode) {
                            Text("Bluetooth LE").tag(0)
                            Text("Wi-Fi").tag(1)
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text("O iPhone não conversa com adaptadores ELM327 de Bluetooth clássico (os que pedem pareamento com PIN 1234 nos Ajustes). Use um adaptador Bluetooth LE (4.0 ou superior) ou Wi-Fi.")
                    }
                    if mode == 0 { bluetoothSection } else { wifiSection }
                }
            }
            .navigationTitle("Conectar veículo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { close() }
                }
            }
            .onAppear { if mode == 0 { ble.startScan() } }
            .onDisappear { ble.stopScan() }
            .onChange(of: mode) { value in
                if value == 0 { ble.startScan() } else { ble.stopScan() }
            }
        }
    }

    private var statusSection: some View {
        Section("Estado") {
            HStack {
                Circle().fill(model.link.color).frame(width: 10, height: 10)
                Text(model.link.title)
                Spacer()
                if model.link.isBusy { ProgressView() }
            }
            switch model.link {
            case .connecting(let stage): Text(stage).font(.footnote).foregroundStyle(.secondary)
            case .failed(let message): Text(message).font(.footnote).foregroundStyle(.red)
            default: EmptyView()
            }
            if let info = model.info {
                InfoRow(label: "Adaptador", value: info.transportName)
                InfoRow(label: "Conexão", value: info.transportKind.label)
                InfoRow(label: "Identificação", value: info.adapterVersion)
                InfoRow(label: "Protocolo detectado", value: info.obdProtocol.displayName)
                InfoRow(label: "Detecção", value: info.protocolAutoDetected ? "Automática pelo adaptador" : "Tentativa protocolo a protocolo")
                InfoRow(label: "ECU", value: model.link.isConnected ? model.ecuState.label : model.link.title)
                InfoRow(label: "Sensores suportados", value: "\(info.supportedPIDs.count)")
                if model.link.isConnected {
                    HStack {
                        Text("Qualidade da conexão").foregroundStyle(.secondary)
                        Spacer()
                        Badge(text: model.stats.quality.label, color: model.stats.quality.color)
                    }
                    .font(.subheadline)
                    if let average = model.stats.averageRoundTrip {
                        InfoRow(label: "Tempo médio de resposta", value: String(format: "%.0f ms", average * 1000))
                    }
                    InfoRow(label: "Comandos / sem resposta / inválidos",
                            value: "\(model.stats.commandsSent) / \(model.stats.timeouts) / \(model.stats.invalidResponses)")
                }
                if let voltage = model.adapterVoltage {
                    InfoRow(label: "Tensão no conector (adaptador)", value: String(format: "%.1f V", voltage))
                }
            }
            NavigationLink {
                CommunicationLogView()
            } label: {
                Label("Registro da comunicação", systemImage: "list.bullet.rectangle")
            }
            if model.info != nil || model.link.isBusy {
                Button("Desconectar", role: .destructive) {
                    Task { await model.disconnect() }
                }
            }
        }
    }

    private var bluetoothSection: some View {
        Section {
            if let message = ble.stateMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if ble.devices.isEmpty, ble.stateMessage == nil {
                HStack {
                    ProgressView()
                    Text("Procurando dispositivos…").foregroundStyle(.secondary)
                }
            }
            ForEach(ble.devices) { device in
                Button {
                    Task { await model.connect(to: .ble(id: device.id, name: device.name)) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).foregroundStyle(.primary)
                            Text("Sinal: \(device.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if device.likelyOBD { Badge(text: "Provável OBD", color: .blue) }
                    }
                }
                .disabled(model.link.isBusy)
            }
        } header: {
            HStack {
                Text("Dispositivos Bluetooth LE")
                Spacer()
                Button(ble.isScanning ? "Parar" : "Buscar") {
                    if ble.isScanning { ble.stopScan() } else { ble.startScan() }
                }
                .font(.footnote)
            }
        } footer: {
            Text("Encaixe o adaptador no conector OBD (sob o painel, lado do motorista) e ligue a ignição. A marca \"Provável OBD\" vem apenas do nome anunciado: a compatibilidade só é confirmada ao conectar.")
        }
    }

    private var wifiSection: some View {
        Section {
            TextField("Endereço IP", text: $wifiHost)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Porta", value: $wifiPort, format: .number.grouping(.never))
                .keyboardType(.numberPad)
            Button("Conectar por Wi-Fi") {
                guard let port = UInt16(exactly: wifiPort) else { return }
                Task { await model.connect(to: .wifi(host: wifiHost.trimmingCharacters(in: .whitespaces), port: port)) }
            }
            .disabled(model.link.isBusy || wifiHost.isEmpty || UInt16(exactly: wifiPort) == nil)
        } header: {
            Text("Adaptador Wi-Fi")
        } footer: {
            Text("Antes de conectar, entre na rede Wi-Fi criada pelo adaptador (Ajustes > Wi-Fi). O endereço mais comum é 192.168.0.10, porta 35000; confira no manual do seu adaptador. Na primeira vez, o iOS pedirá permissão de acesso à rede local.")
        }
    }
}
