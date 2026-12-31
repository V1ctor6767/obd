import OBDCore
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Tipo", selection: $tab) {
                    Text("Diagnósticos").tag(0)
                    Text("Viagens").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                if tab == 1 {
                    TripsListView()
                } else if model.records.isEmpty {
                    EmptyState(symbol: "clock.arrow.circlepath", title: "Nenhum diagnóstico salvo",
                               message: "Depois de analisar o veículo, salve o diagnóstico na aba Análise. Tudo fica guardado somente neste iPhone.")
                } else {
                    List {
                        ForEach(model.records) { record in
                            NavigationLink {
                                RecordDetailView(recordID: record.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                    Text(record.vehicleTitle).font(.subheadline).foregroundStyle(.secondary)
                                    Text(summary(record)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            let targets = offsets.map { model.records[$0] }
                            Task { for record in targets { await model.delete(record) } }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Histórico")
        }
    }

    private func summary(_ record: DiagnosticRecord) -> String {
        let codes = record.confirmedDTCs.map { "\($0.count) código(s) confirmado(s)" } ?? "falhas não lidas"
        return "\(codes) · \(record.readings.count) sensores"
    }
}

struct RecordDetailView: View {
    @EnvironmentObject private var model: AppModel
    let recordID: UUID

    @State private var notes = ""
    @State private var pdfURL: URL?
    @State private var exportError: String?

    private var record: DiagnosticRecord? { model.records.first { $0.id == recordID } }

    var body: some View {
        Group {
            if let record {
                content(record)
            } else {
                EmptyState(symbol: "trash", title: "Diagnóstico removido", message: "Este registro não existe mais.")
            }
        }
        .navigationTitle("Diagnóstico")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { notes = record?.notes ?? "" }
    }

    @ViewBuilder
    private func content(_ record: DiagnosticRecord) -> some View {
        let vehicle = model.vehicleProfile(for: record)
        let sections = ReportBuilder.sections(for: record, vehicle: vehicle)
        List {
            ForEach(sections) { section in
                if section.title != "Observações do usuário" {
                    Section(section.title) {
                        ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.subheadline)
                        }
                    }
                }
            }
            Section("Observações do usuário") {
                TextField("Observações", text: $notes, axis: .vertical)
                    .lineLimit(2...8)
                Button("Salvar observações") {
                    Task { await model.updateNotes(notes, for: record) }
                }
                .disabled(notes == record.notes)
            }
            if let previous = model.previousRecord(before: record) {
                Section {
                    NavigationLink("Comparar com \(previous.date.formatted(date: .abbreviated, time: .shortened))") {
                        ComparisonView(older: previous, newer: record)
                    }
                } footer: {
                    Text("Compara com o diagnóstico anterior do mesmo veículo.")
                }
            }
            Section("Exportar") {
                Button {
                    export(record, vehicle: vehicle)
                } label: {
                    Label("Gerar relatório em PDF", systemImage: "doc.richtext")
                }
                if let pdfURL {
                    ShareLink(item: pdfURL) {
                        Label("Compartilhar PDF", systemImage: "square.and.arrow.up")
                    }
                }
                ShareLink(item: ReportBuilder.plainText(for: record, vehicle: vehicle)) {
                    Label("Compartilhar como texto", systemImage: "text.alignleft")
                }
                if let exportError {
                    Text(exportError).font(.footnote).foregroundStyle(.red)
                }
            }
        }
    }

    private func export(_ record: DiagnosticRecord, vehicle: VehicleProfile?) {
        do {
            let stamp = record.date.formatted(.iso8601.year().month().day())
            pdfURL = try PDFExporter.export(sections: ReportBuilder.sections(for: record, vehicle: vehicle),
                                            title: "Relatório de diagnóstico OBD2",
                                            subtitle: record.vehicleTitle,
                                            fileName: "diagnostico-\(stamp).pdf")
            exportError = nil
        } catch {
            pdfURL = nil
            exportError = "Não foi possível gerar o PDF: \(error.localizedDescription)"
        }
    }
}

struct ComparisonView: View {
    let older: DiagnosticRecord
    let newer: DiagnosticRecord

    var body: some View {
        let comparison = RecordComparison.compare(older: older, newer: newer)
        List {
            Section {
                InfoRow(label: "Anterior", value: older.date.formatted(date: .abbreviated, time: .shortened))
                InfoRow(label: "Atual", value: newer.date.formatted(date: .abbreviated, time: .shortened))
            }
            Section("Códigos de falha") {
                codes("Novos", comparison.newDTCs, .red)
                codes("Continuam presentes", comparison.persistingDTCs, .orange)
                codes("Não aparecem mais", comparison.clearedDTCs, .green)
            }
            Section {
                if comparison.readingDeltas.isEmpty {
                    Text("Não há sensores com valor numérico nos dois diagnósticos.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(comparison.readingDeltas) { delta in
                    let definition = PIDCatalog.definition(for: delta.pid)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(delta.name).font(.subheadline)
                        HStack {
                            Text("\(format(delta.before, definition)) → \(format(delta.after, definition))")
                            Spacer()
                            Text(String(format: "%+.\(definition?.fractionDigits ?? 1)f", delta.delta))
                                .foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        .monospacedDigit()
                    }
                }
            } header: {
                Text("Leituras dos sensores")
            } footer: {
                Text("As leituras são instantâneas e dependem das condições no momento (temperatura, rotação, carga). Diferenças entre dois diagnósticos não indicam, por si, um problema.")
            }
        }
        .navigationTitle("Comparação")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func format(_ value: Double, _ definition: PIDDefinition?) -> String {
        definition?.format(.number(value)) ?? String(format: "%.1f", value)
    }

    @ViewBuilder
    private func codes(_ label: String, _ list: [DTC], _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(list.isEmpty ? "—" : list.map { $0.code }.joined(separator: ", "))
                .foregroundStyle(list.isEmpty ? Color.secondary : color)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
