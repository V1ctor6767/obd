import Charts
import OBDCore
import SwiftUI

struct SensorsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if model.info == nil {
                    EmptyState(symbol: "gauge.medium", title: "Sem conexão",
                               message: "Conecte ao veículo na aba Início. A lista de sensores é montada com o que a ECU declarar suportar — nada é presumido.")
                } else {
                    list
                }
            }
            .navigationTitle("Sensores")
        }
    }

    private var supported: [PIDDefinition] { PIDCatalog.all.filter { model.supportedPIDs.contains($0.pid) } }
    private var unsupported: [PIDDefinition] { PIDCatalog.all.filter { !model.supportedPIDs.contains($0.pid) } }

    private var list: some View {
        List {
            if !model.link.isConnected {
                Section {
                    Label(model.link.title + " — os valores abaixo não estão sendo atualizados.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if model.link.isConnected, model.ecuState == .recovering || model.ecuState == .silent {
                Section {
                    Label(model.ecuState == .recovering
                          ? "A ECU parou de responder. Restabelecendo a comunicação…"
                          : "A ECU não está respondendo. Confira se a ignição está ligada; o app continua tentando.",
                          systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            ForEach(PIDCategory.allCases, id: \.self) { category in
                let items = supported.filter { $0.category == category }
                if !items.isEmpty {
                    Section(category.label) {
                        ForEach(items) { definition in
                            NavigationLink {
                                SensorDetailView(definition: definition)
                            } label: {
                                SensorRow(definition: definition)
                            }
                        }
                    }
                }
            }
            if let estimate = model.fuelEstimate {
                Section {
                    InfoRow(label: "Vazão de combustível", value: String(format: "%.2f L/h", estimate.litersPerHour))
                    if let kmPerLiter = estimate.kmPerLiter {
                        InfoRow(label: "Consumo instantâneo", value: String(format: "%.1f km/L", kmPerLiter))
                    }
                } header: {
                    Text("Consumo estimado")
                } footer: {
                    Text(estimate.assumptions.joined(separator: " "))
                }
            } else {
                Section {
                    Text(model.vehicle.fuelInUse == .unknown
                         ? "Para estimar o consumo, informe nas Configurações qual combustível está no tanque."
                         : "A ECU não fornece dados suficientes para estimar o consumo no momento.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Consumo estimado")
                }
            }
            Section {
                DisclosureGroup("Não suportados por este veículo (\(unsupported.count))") {
                    ForEach(unsupported) { definition in
                        HStack {
                            Text(definition.name).font(.subheadline)
                            Spacer()
                            Badge(text: "Não suportado", color: .secondary)
                        }
                    }
                }
            } footer: {
                Text("\"Não suportado\" significa que a ECU declarou não fornecer o dado pelo OBD2 genérico. Não indica defeito.")
            }
        }
    }
}

private struct SensorRow: View {
    @EnvironmentObject private var model: AppModel
    let definition: PIDDefinition

    var body: some View {
        let status = model.status(for: definition.pid)
        let monitored = model.selectedPIDs.contains(definition.pid) || AppModel.dashboardPIDs.contains(definition.pid)
        HStack(spacing: 12) {
            Button {
                model.toggleSelection(definition.pid)
            } label: {
                Image(systemName: monitored ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(monitored ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(AppModel.dashboardPIDs.contains(definition.pid))
            .accessibilityLabel(monitored ? "Parar de acompanhar" : "Acompanhar")

            VStack(alignment: .leading, spacing: 2) {
                Text(definition.name).font(.subheadline)
                Text("PID \(definition.hexCode)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let value = status?.value {
                Text(definition.format(value))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            } else if let status {
                Badge(text: status.label, color: status.color)
            } else {
                Text(monitored ? "Aguardando" : "Não acompanhado")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SensorDetailView: View {
    @EnvironmentObject private var model: AppModel
    let definition: PIDDefinition

    var body: some View {
        let samples = model.series[definition.pid] ?? []
        let status = model.status(for: definition.pid)
        List {
            Section("Leitura atual") {
                HStack {
                    Text(displayText(status, pid: definition.pid))
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    if let status { Badge(text: status.label, color: status.color) }
                }
                Toggle("Acompanhar este sensor", isOn: Binding(
                    get: { model.selectedPIDs.contains(definition.pid) || AppModel.dashboardPIDs.contains(definition.pid) },
                    set: { _ in model.toggleSelection(definition.pid) }))
                    .disabled(AppModel.dashboardPIDs.contains(definition.pid))
            }
            if samples.count >= 2 {
                Section("Variação ao longo do tempo") {
                    Chart(samples, id: \.time) { sample in
                        LineMark(x: .value("Hora", sample.time), y: .value(definition.shortName, sample.value))
                            .interpolationMethod(.monotone)
                    }
                    .chartYAxisLabel(definition.unit)
                    .frame(height: 220)
                    .padding(.vertical, 8)

                    let values = samples.map { $0.value }
                    InfoRow(label: "Mínimo", value: definition.format(.number(values.min() ?? 0)))
                    InfoRow(label: "Máximo", value: definition.format(.number(values.max() ?? 0)))
                    InfoRow(label: "Média", value: definition.format(.number(values.reduce(0, +) / Double(values.count))))
                    InfoRow(label: "Leituras", value: "\(samples.count)")
                }
            } else {
                Section {
                    Text("O gráfico aparece quando houver ao menos duas leituras numéricas deste sensor.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(definition.shortName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
