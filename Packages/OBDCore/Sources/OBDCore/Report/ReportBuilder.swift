import Foundation

public struct ReportSection: Sendable, Equatable, Identifiable {
    public let title: String
    public let lines: [String]
    public var id: String { title }
}

/// Monta o conteúdo do relatório de um diagnóstico. A renderização em PDF fica no app.
public enum ReportBuilder {

    public static let disclaimer = "Relatório gerado a partir de dados lidos pelo OBD2 genérico, que cobre principalmente motor e emissões. Códigos de falha e observações indicam onde investigar; não comprovam defeito em uma peça específica. ABS, airbag, imobilizador, painel e demais módulos não são cobertos."

    public static func sections(for record: DiagnosticRecord, vehicle: VehicleProfile?) -> [ReportSection] {
        var sections: [ReportSection] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.dateFormat = "dd/MM/yyyy HH:mm"

        var identification = ["Data: \(formatter.string(from: record.date))", "Veículo: \(record.vehicleTitle)"]
        if let vehicle {
            identification.append("Motorização: \(vehicle.engine)")
            identification.append("Versão: \(vehicle.trim)")
        }
        identification.append("VIN: \(record.vin ?? "não informado pela ECU")")
        identification.append("Protocolo: \(record.protocolName)")
        identification.append("Adaptador: \(record.adapterDescription) — \(record.transport.label)")
        if let voltage = record.adapterVoltage {
            identification.append(String(format: "Tensão no conector OBD (medida pelo adaptador): %.1f V", voltage))
        }
        sections.append(ReportSection(title: "Identificação", lines: identification))

        var faults: [String] = []
        func describe(_ codes: [DTC]?, _ label: String) {
            guard let codes else {
                faults.append("\(label): leitura não realizada ou não respondida pela ECU.")
                return
            }
            if codes.isEmpty {
                faults.append("\(label): nenhum código.")
                return
            }
            for dtc in codes {
                let info = DTCKnowledgeBase.info(for: dtc, vehicle: vehicle)
                let description = info.standardDescription
                    ?? (info.isManufacturerSpecific ? "código definido pelo fabricante (sem descrição na base)" : "sem descrição na base")
                faults.append("\(label) — \(dtc.code): \(description)")
            }
        }
        describe(record.confirmedDTCs, "Confirmados")
        describe(record.pendingDTCs, "Pendentes")
        describe(record.permanentDTCs, "Permanentes")
        sections.append(ReportSection(title: "Códigos de falha", lines: faults))

        if let frame = record.freezeFrame {
            sections.append(ReportSection(
                title: "Quadro congelado (freeze frame) — \(frame.dtc.code)",
                lines: frame.values.map { "\($0.name): \($0.formatted)" }))
        }

        if let monitors = record.monitors {
            var lines = ["Luz de falha (MIL): \(monitors.milOn ? "acesa" : "apagada")",
                         "Códigos contados pela ECU: \(monitors.dtcCount)"]
            lines += monitors.supportedMonitors.map { "\($0.name): \($0.complete ? "concluído" : "não concluído")" }
            sections.append(ReportSection(title: "Monitores de prontidão", lines: lines))
        }

        if !record.readings.isEmpty {
            sections.append(ReportSection(title: "Leituras dos sensores",
                                          lines: record.readings.map { "\($0.name): \($0.formatted)" }))
        }

        if let analysis = record.analysis {
            var lines: [String] = []
            if analysis.findings.isEmpty {
                lines.append("Nenhuma observação com os dados disponíveis. Isso não garante ausência de problemas.")
            }
            for finding in analysis.findings {
                lines.append("• \(finding.title) (gravidade estimada: \(finding.severity.label))")
                lines.append("  O que foi identificado: \(finding.summary)")
                lines.append("  Dados: " + finding.evidence.joined(separator: "; "))
                if !finding.possibleCauses.isEmpty {
                    lines.append("  Causas possíveis (hipóteses): " + finding.possibleCauses.joined(separator: "; "))
                }
                if !finding.checks.isEmpty {
                    lines.append("  Verificar: " + finding.checks.joined(separator: " "))
                }
                lines.append("  Próximo teste: \(finding.nextTest)")
            }
            for item in analysis.insufficientData {
                lines.append("Dados insuficientes — \(item)")
            }
            sections.append(ReportSection(title: "Análise do veículo", lines: lines))
        }

        if !record.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(ReportSection(title: "Observações do usuário", lines: [record.notes]))
        }
        sections.append(ReportSection(title: "Aviso", lines: [disclaimer]))
        return sections
    }

    public static func plainText(for record: DiagnosticRecord, vehicle: VehicleProfile?) -> String {
        sections(for: record, vehicle: vehicle)
            .map { "\($0.title.uppercased())\n" + $0.lines.joined(separator: "\n") }
            .joined(separator: "\n\n")
    }
}
