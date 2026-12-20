import OBDCore
import SwiftUI

/// Mostra as trocas brutas com o adaptador. Serve para entender por que a ECU
/// não responde: o texto pode ser compartilhado para análise.
struct CommunicationLogView: View {
    @EnvironmentObject private var model: AppModel
    @State private var entries: [TrafficEntry] = []

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    var body: some View {
        List {
            Section {
                Button {
                    Task { await reload() }
                } label: {
                    Label("Atualizar", systemImage: "arrow.clockwise")
                }
                if !entries.isEmpty {
                    ShareLink(item: exportText) {
                        Label("Compartilhar registro", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text("Últimos comandos enviados ao adaptador e o que ele respondeu, do mais recente para o mais antigo. \"NO DATA\" significa que o adaptador está funcionando, mas a ECU não respondeu àquele pedido.")
            }
            if entries.isEmpty {
                Section {
                    Text("Nenhuma comunicação registrada. Conecte ao adaptador primeiro.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("\(entries.count) trocas") {
                    ForEach(entries.reversed()) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(entry.command).font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                Spacer()
                                Text("\(Self.clock.string(from: entry.time)) · \(Int(entry.duration * 1000)) ms")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.response.isEmpty ? "(vazio)" : entry.response)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(entry.response.hasPrefix("‹") ? Color.orange : Color.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Registro da comunicação")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func reload() async {
        entries = await model.trafficLog()
    }

    private var exportText: String {
        var lines = ["Registro da comunicação OBD2"]
        if let info = model.info {
            lines.append("Adaptador: \(info.transportName) — \(info.adapterVersion) — \(info.transportKind.label)")
            lines.append("Protocolo: \(info.obdProtocol.displayName)")
            lines.append("PIDs suportados: " + info.supportedPIDs.sorted().map { String(format: "%02X", $0) }.joined(separator: " "))
        }
        lines.append("Estado da ECU: \(model.ecuState.label)")
        lines.append("")
        for entry in entries {
            lines.append("\(Self.clock.string(from: entry.time))  > \(entry.command)")
            lines.append("              < \(entry.response)  (\(Int(entry.duration * 1000)) ms)")
        }
        return lines.joined(separator: "\n")
    }
}
