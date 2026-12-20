import OBDCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showConnect = false
    @State private var showSettings = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    connectionCard
                    vehicleCard
                    LazyVGrid(columns: columns, spacing: 12) {
                        MetricTile(title: "Rotação", symbol: "gauge.high", pid: PID.rpm, status: model.status(for: PID.rpm))
                        MetricTile(title: "Temp. do motor", symbol: "thermometer.medium", pid: PID.coolantTemp, status: model.status(for: PID.coolantTemp))
                        MetricTile(title: "Velocidade", symbol: "speedometer", pid: PID.speed, status: model.status(for: PID.speed))
                        voltageTile
                    }
                    faultsCard
                    Text(limitationsText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("OBD Classic")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Configurações")
                }
            }
            .sheet(isPresented: $showConnect) { ConnectView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private var connectionCard: some View {
        Card {
            HStack {
                Circle().fill(model.link.color).frame(width: 10, height: 10)
                Text(model.link.title).font(.headline)
                Spacer()
                if model.link.isBusy { ProgressView() }
            }
            switch model.link {
            case .connecting(let stage):
                Text(stage).font(.subheadline).foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            if let info = model.info {
                InfoRow(label: "Adaptador", value: "\(info.transportName) (\(info.transportKind.label))")
                InfoRow(label: "Protocolo", value: info.obdProtocol.displayName)
                InfoRow(label: "Comunicação", value: communicationText)
            }
            Button {
                showConnect = true
            } label: {
                Text(model.info == nil ? "Conectar ao veículo" : "Gerenciar conexão")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var communicationText: String {
        guard model.link.isConnected else { return model.link.title }
        return "Qualidade: \(model.stats.quality.label)"
    }

    private var vehicleCard: some View {
        Card {
            Label(model.vehicle.title, systemImage: "car.fill").font(.headline)
            Text([model.vehicle.engine, model.vehicle.trim].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let vin = model.vehicle.vin, !vin.isEmpty {
                InfoRow(label: model.vehicle.vinIsFromECU ? "VIN (lido da ECU)" : "VIN (informado)", value: vin)
            }
        }
    }

    /// Mostra a tensão da ECU (PID 42) quando existe; senão, a medida pelo adaptador, identificada como tal.
    @ViewBuilder private var voltageTile: some View {
        if model.status(for: PID.moduleVoltage)?.value != nil || model.adapterVoltage == nil {
            MetricTile(title: "Tensão (ECU)", symbol: "bolt.fill", pid: PID.moduleVoltage, status: model.status(for: PID.moduleVoltage))
        } else {
            MetricTile(title: "Tensão (adaptador)", symbol: "bolt.fill", pid: PID.moduleVoltage,
                       status: model.adapterVoltage.map { SensorStatus.available(.number($0)) })
        }
    }

    private var faultsCard: some View {
        Card {
            HStack {
                Label("Falhas registradas", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Spacer()
                if let count = model.confirmedCount {
                    Text("\(count)")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .foregroundStyle(count == 0 ? Color.green : Color.red)
                }
            }
            if let result = model.dtcs[.confirmed] {
                Text(result.ecuResponded
                     ? (result.codes.isEmpty ? "Nenhum código confirmado na última leitura." : result.codes.map { $0.code }.joined(separator: ", "))
                     : "A ECU não respondeu à leitura de códigos.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Leitura ainda não realizada. Abra a aba Falhas para ler os códigos.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let monitors = model.monitors {
                InfoRow(label: "Luz de injeção (MIL)", value: monitors.milOn ? "Acesa" : "Apagada")
            }
        }
    }
}
