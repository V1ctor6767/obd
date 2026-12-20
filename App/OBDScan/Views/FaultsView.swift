import OBDCore
import SwiftUI

struct FaultsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                actionsSection
                ForEach(DTCKind.allCases, id: \.self) { kind in
                    codesSection(kind)
                }
                freezeFrameSection
                monitorsSection
                clearSection
            }
            .navigationTitle("Falhas")
            .confirmationDialog("Apagar os códigos de falha?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Apagar códigos de falha", role: .destructive) {
                    // A confirmação nasce aqui, do toque do usuário, e só então segue para a ECU.
                    let confirmation = ClearConfirmation(userConfirmedAt: Date())
                    Task { await model.clearFaults(confirmation: confirmation) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Apagar não corrige a causa do defeito. A limpeza também apaga o quadro congelado (freeze frame) e zera os monitores de prontidão. Se o problema continuar, os códigos voltarão. Salve o diagnóstico antes, se quiser manter o registro.")
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                Task { await model.readFaults() }
            } label: {
                HStack {
                    Label("Ler falhas da ECU", systemImage: "arrow.clockwise")
                    Spacer()
                    if model.isReadingFaults { ProgressView() }
                }
            }
            .disabled(!model.link.isConnected || model.isReadingFaults)
            if let message = model.faultMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            if !model.link.isConnected {
                Text("Conecte ao veículo para ler os códigos.")
            }
        }
    }

    @ViewBuilder
    private func codesSection(_ kind: DTCKind) -> some View {
        Section(kind.label) {
            if let result = model.dtcs[kind] {
                if !result.ecuResponded {
                    Text(kind == .permanent
                         ? "A ECU não respondeu a este serviço. Códigos permanentes (serviço 0A) não existem em todas as centrais."
                         : "A ECU não respondeu a este pedido. Isso não confirma ausência de códigos.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if result.codes.isEmpty {
                    Label("Nenhum código", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } else {
                    ForEach(result.codes) { dtc in
                        NavigationLink {
                            DTCDetailView(dtc: dtc, kind: kind)
                        } label: {
                            DTCRow(dtc: dtc, vehicle: model.vehicle)
                        }
                    }
                }
            } else {
                Text("Leitura não realizada.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var freezeFrameSection: some View {
        Section {
            if let frame = model.freezeFrame {
                InfoRow(label: "Código que gerou o registro", value: frame.dtc.code)
                ForEach(frame.values) { value in
                    InfoRow(label: value.name, value: value.formatted)
                }
            } else {
                Text(model.freezeFrameChecked
                     ? "A ECU não tem quadro congelado armazenado, ou não oferece este serviço."
                     : "Leitura não realizada.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Quadro congelado (freeze frame)")
        } footer: {
            Text("Condições do motor registradas pela ECU no momento em que a falha foi detectada.")
        }
    }

    @ViewBuilder private var monitorsSection: some View {
        Section("Monitores de prontidão") {
            if let monitors = model.monitors {
                InfoRow(label: "Luz de injeção (MIL)", value: monitors.milOn ? "Acesa" : "Apagada")
                InfoRow(label: "Códigos contados pela ECU", value: "\(monitors.dtcCount)")
                ForEach(monitors.supportedMonitors) { monitor in
                    HStack {
                        Text(monitor.name).font(.subheadline)
                        Spacer()
                        Badge(text: monitor.complete ? "Concluído" : "Não concluído", color: monitor.complete ? .green : .orange)
                    }
                }
            } else {
                Text("Leitura não realizada ou não respondida pela ECU.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var clearSection: some View {
        Section {
            Button("Apagar códigos de falha…", role: .destructive) {
                confirmClear = true
            }
            .disabled(!model.link.isConnected || model.isReadingFaults)
        } footer: {
            Text("O app nunca apaga falhas por conta própria. Faça a limpeza com a ignição ligada e o motor desligado.")
        }
    }
}

private struct DTCRow: View {
    let dtc: DTC
    let vehicle: VehicleProfile

    var body: some View {
        let info = DTCKnowledgeBase.info(for: dtc, vehicle: vehicle)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(dtc.code).font(.headline).monospaced()
                if let severity = info.severity {
                    Badge(text: severity.label, color: severity.color)
                }
                if info.isManufacturerSpecific {
                    Badge(text: "Fabricante", color: .secondary)
                }
            }
            Text(info.standardDescription ?? (info.isManufacturerSpecific
                                              ? "Código definido pelo fabricante — sem descrição na base"
                                              : "Sem descrição na base do aplicativo"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct DTCDetailView: View {
    @EnvironmentObject private var model: AppModel
    let dtc: DTC
    let kind: DTCKind

    var body: some View {
        let info = DTCKnowledgeBase.info(for: dtc, vehicle: model.vehicle)
        List {
            Section("Descrição padronizada") {
                if let description = info.standardDescription {
                    Text(description)
                } else if info.isManufacturerSpecific {
                    Text("Este é um código definido pelo fabricante. O app não tem documentação confiável da montadora para ele e, por isso, não apresenta uma descrição.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Código padronizado ainda não incluído na base do aplicativo.")
                        .foregroundStyle(.secondary)
                }
                InfoRow(label: "Situação", value: kind.label)
                InfoRow(label: "Sistema relacionado", value: info.system)
                if let severity = info.severity {
                    HStack {
                        Text("Gravidade estimada").foregroundStyle(.secondary)
                        Spacer()
                        Badge(text: severity.label, color: severity.color)
                    }
                    .font(.subheadline)
                }
            }
            if let note = info.vehicleNote {
                Section("Observação para \(model.vehicle.title)") {
                    Text(note).font(.subheadline)
                }
            }
            if !info.possibleCauses.isEmpty || !info.components.isEmpty {
                Section {
                    BulletList(title: "Causas possíveis", items: info.possibleCauses)
                    BulletList(title: "Componentes que podem estar envolvidos", items: info.components)
                } header: {
                    Text("Hipóteses de diagnóstico")
                } footer: {
                    Text("São hipóteses a verificar. O código indica onde a ECU percebeu algo fora do esperado — não comprova que uma peça está com defeito.")
                }
            }
            if !info.checks.isEmpty {
                Section("Verificações recomendadas") {
                    BulletList(title: "", items: info.checks)
                }
            }
            if let frame = model.freezeFrame, frame.dtc == dtc {
                Section("Dados complementares — quadro congelado") {
                    ForEach(frame.values) { value in
                        InfoRow(label: value.name, value: value.formatted)
                    }
                }
            }
        }
        .navigationTitle(dtc.code)
        .navigationBarTitleDisplayMode(.inline)
    }
}
