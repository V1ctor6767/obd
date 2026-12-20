import OBDCore
import SwiftUI

extension Severity {
    var color: Color {
        switch self {
        case .info: return .blue
        case .low: return .teal
        case .moderate: return .orange
        case .high: return .red
        case .critical: return .purple
        }
    }
}

extension SensorStatus {
    var color: Color {
        switch self {
        case .available: return .green
        case .notSupported: return .secondary
        case .noResponse: return .orange
        case .invalid: return .orange
        case .connectionLost: return .red
        }
    }
}

extension AppModel.Link {
    var color: Color {
        switch self {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }
}

extension LinkQuality {
    var color: Color {
        switch self {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        case .unknown: return .secondary
        }
    }
}

/// Texto do valor de um sensor, ou a situação quando não há valor. Nunca mostra número inventado.
func displayText(_ status: SensorStatus?, pid: UInt8) -> String {
    guard let status else { return "—" }
    guard let value = status.value else { return status.label }
    return PIDCatalog.definition(for: pid)?.format(value) ?? "—"
}

struct Card<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Bloco de um sensor no painel inicial.
struct MetricTile: View {
    let title: String
    let symbol: String
    let pid: UInt8
    let status: SensorStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let value = status?.value {
                Text(PIDCatalog.definition(for: pid)?.format(value) ?? "—")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            } else {
                Text(status?.label ?? "Sem leitura")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(status?.color ?? .secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

struct BulletList: View {
    let title: String
    let items: [String]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(item).font(.subheadline)
                    }
                }
            }
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

let limitationsText = "O OBD2 genérico dá acesso principalmente a dados do motor e de emissões. ABS, airbag, módulo de carroceria, imobilizador e painel usam protocolos próprios da montadora e não são lidos por este app. Um sensor sem resposta ou não suportado não significa componente com defeito."
