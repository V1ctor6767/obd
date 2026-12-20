import OBDCore
import SwiftUI

struct AnalysisView: View {
    @EnvironmentObject private var model: AppModel
    @State private var notes = ""
    @State private var saveResult: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        model.runAnalysis()
                        saveResult = nil
                    } label: {
                        Label("Analisar dados lidos", systemImage: "waveform.path.ecg")
                    }
                    .disabled(model.info == nil)
                } footer: {
                    Text("A análise usa somente os dados lidos do veículo nesta sessão. Os limites são genéricos, não são especificações da montadora: cada observação é uma hipótese a verificar, não um laudo.")
                }

                if let report = model.analysis {
                    reportSections(report)
                    saveSection
                } else if model.info == nil {
                    Section {
                        EmptyState(symbol: "stethoscope", title: "Sem dados",
                                   message: "Conecte ao veículo, deixe o painel de sensores coletar leituras por alguns minutos e leia as falhas antes de analisar.")
                    }
                }
            }
            .navigationTitle("Análise do veículo")
        }
    }

    @ViewBuilder
    private func reportSections(_ report: AnalysisReport) -> some View {
        Section {
            InfoRow(label: "Gerada em", value: report.generatedAt.formatted(date: .abbreviated, time: .shortened))
            InfoRow(label: "Leituras consideradas", value: "\(report.sampleCount)")
            if report.findings.isEmpty {
                Label("Nenhuma observação com os dados disponíveis.", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                Text("Isso não garante ausência de problemas: a análise só enxerga o que o OBD2 genérico fornece.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(report.findings) { finding in
            Section {
                FindingView(finding: finding)
            }
        }
        if !report.insufficientData.isEmpty {
            Section {
                ForEach(report.insufficientData, id: \.self) { item in
                    Label(item, systemImage: "questionmark.circle")
                        .font(.footnote)
                }
            } header: {
                Text("Dados insuficientes")
            } footer: {
                Text("Estas avaliações não foram feitas porque faltaram dados. Nenhuma conclusão foi tirada sobre elas.")
            }
        }
    }

    private var saveSection: some View {
        Section {
            TextField("Observações (sintomas, condições, serviços feitos…)", text: $notes, axis: .vertical)
                .lineLimit(3...8)
            Button {
                Task {
                    let saved = await model.saveDiagnostic(notes: notes)
                    saveResult = saved ? "Diagnóstico salvo no histórico." : "Não foi possível salvar o diagnóstico."
                    if saved { notes = "" }
                }
            } label: {
                Label("Salvar diagnóstico no histórico", systemImage: "square.and.arrow.down")
            }
            .disabled(!model.canSaveDiagnostic)
            if let saveResult {
                Text(saveResult).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Registrar")
        }
    }
}

struct FindingView: View {
    let finding: Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(finding.title).font(.headline)
                Spacer()
                Badge(text: finding.severity.label, color: finding.severity.color)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("O que foi identificado")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(finding.summary).font(.subheadline)
            }
            BulletList(title: "Parâmetros que sustentam a observação", items: finding.evidence)
            BulletList(title: "Causas possíveis (hipóteses)", items: finding.possibleCauses)
            BulletList(title: "O que verificar", items: finding.checks)
            VStack(alignment: .leading, spacing: 4) {
                Text("Próximo teste recomendado")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(finding.nextTest).font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }
}
