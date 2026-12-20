import OBDCore
import PhotosUI
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showConnect = false
    @State private var showSettings = false
    @State private var showPhotoPicker = false
    @State private var pickedPhoto: PhotosPickerItem?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    hero
                    ecuBanner
                    LazyVGrid(columns: columns, spacing: 12) {
                        GaugeTile(title: "Rotação", symbol: "gauge.high", unit: "rpm", status: model.status(for: PID.rpm),
                                  range: 0...7000, digits: 0, tint: .blue)
                        GaugeTile(title: "Temp. do motor", symbol: "thermometer.medium", unit: "°C", status: model.status(for: PID.coolantTemp),
                                  range: 0...130, digits: 0, tint: .orange)
                        GaugeTile(title: "Velocidade", symbol: "speedometer", unit: "km/h", status: model.status(for: PID.speed),
                                  range: 0...200, digits: 0, tint: .green)
                        voltageTile
                    }
                    connectionCard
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Configurações")
                }
            }
            .sheet(isPresented: $showConnect) { ConnectView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .photosPicker(isPresented: $showPhotoPicker, selection: $pickedPhoto, matching: .images)
            .onChange(of: pickedPhoto) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        model.setVehiclePhoto(data)
                    }
                    pickedPhoto = nil
                }
            }
        }
    }

    // MARK: - Destaque com a imagem do veículo

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let photo = model.vehiclePhoto {
                    Color.clear.overlay(Image(uiImage: photo).resizable().scaledToFill())
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(red: 0.12, green: 0.20, blue: 0.38), Color(red: 0.04, green: 0.07, blue: 0.15)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        CarIllustration()
                            .padding(.horizontal, 30)
                            .padding(.top, 20)
                            .padding(.bottom, 56)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.vehicle.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text([model.vehicle.engine, model.vehicle.trim].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(16)
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Circle().fill(model.link.color).frame(width: 8, height: 8)
                Text(model.link.title).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(12)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                Button {
                    showPhotoPicker = true
                } label: {
                    Label(model.vehiclePhoto == nil ? "Escolher foto do veículo" : "Trocar foto", systemImage: "photo")
                }
                if model.vehiclePhoto != nil {
                    Button(role: .destructive) {
                        model.removeVehiclePhoto()
                    } label: {
                        Label("Remover foto", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "camera.fill")
                    .font(.footnote)
                    .padding(9)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(12)
            .accessibilityLabel("Foto do veículo")
        }
    }

    @ViewBuilder private var ecuBanner: some View {
        if model.link.isConnected, model.ecuState == .recovering || model.ecuState == .silent {
            HStack(alignment: .top, spacing: 10) {
                if model.ecuState == .recovering {
                    ProgressView()
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(model.ecuState == .recovering
                     ? "A ECU parou de responder. Restabelecendo a comunicação…"
                     : "O adaptador está conectado, mas a ECU não responde. Confira se a ignição está ligada; o app continua tentando.")
                    .font(.subheadline)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Cartões

    private var connectionCard: some View {
        Card {
            HStack {
                Label("Conexão", systemImage: "dot.radiowaves.left.and.right").font(.headline)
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
                InfoRow(label: "ECU", value: model.link.isConnected ? model.ecuState.label : model.link.title)
                if model.link.isConnected {
                    InfoRow(label: "Qualidade da conexão", value: model.stats.quality.label)
                }
            }
            if let vin = model.vehicle.vin, !vin.isEmpty {
                InfoRow(label: model.vehicle.vinIsFromECU ? "VIN (lido da ECU)" : "VIN (informado)", value: vin)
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

    /// Mostra a tensão da ECU (PID 42) quando existe; senão, a medida pelo adaptador, identificada como tal.
    @ViewBuilder private var voltageTile: some View {
        if model.status(for: PID.moduleVoltage)?.value != nil || model.adapterVoltage == nil {
            GaugeTile(title: "Tensão (ECU)", symbol: "bolt.fill", unit: "V", status: model.status(for: PID.moduleVoltage),
                      range: 9...16, digits: 1, tint: .yellow)
        } else {
            GaugeTile(title: "Tensão (adaptador)", symbol: "bolt.fill", unit: "V",
                      status: model.adapterVoltage.map { SensorStatus.available(.number($0)) },
                      range: 9...16, digits: 1, tint: .yellow)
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

/// Mostrador circular de um sensor. Sem leitura, mostra a situação em vez de um valor.
struct GaugeTile: View {
    let title: String
    let symbol: String
    let unit: String
    let status: SensorStatus?
    let range: ClosedRange<Double>
    let digits: Int
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            if let number = status?.value?.number {
                Gauge(value: min(max(number, range.lowerBound), range.upperBound), in: range) {
                    Image(systemName: symbol)
                } currentValueLabel: {
                    Text(String(format: "%.\(digits)f", number)).monospacedDigit()
                }
                .gaugeStyle(.accessoryCircular)
                .tint(tint)
                .scaleEffect(1.55)
                .frame(height: 92)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            } else {
                ZStack {
                    Circle()
                        .trim(from: 0.12, to: 0.88)
                        .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(90))
                        .frame(width: 78, height: 78)
                    Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
                }
                .frame(height: 92)
                Text(status?.label ?? "Sem leitura")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(status?.color ?? .secondary)
                    .multilineTextAlignment(.center)
            }
            Text(title).font(.subheadline.weight(.medium))
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
