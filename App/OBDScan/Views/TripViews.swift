import OBDCore
import SwiftUI

func durationText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 { return "\(hours) h " + String(format: "%02d", minutes) + " min" }
    if minutes > 0 { return "\(minutes) min " + String(format: "%02d", secs) + " s" }
    return "\(secs) s"
}

/// Orientação inicial, mostrada enquanto não há conexão.
struct GettingStartedCard: View {
    let connect: () -> Void

    private let steps = [
        "Encaixe o adaptador OBD2 no conector sob o painel, do lado do motorista.",
        "Ligue a ignição (não precisa dar partida).",
        "Toque em Conectar e escolha o adaptador na lista."
    ]

    var body: some View {
        Card {
            Label("Como começar", systemImage: "play.circle.fill").font(.headline)
            ForEach(steps.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold))
                        .frame(width: 22, height: 22)
                        .background(Color.accentColor.opacity(0.2), in: Circle())
                    Text(steps[index]).font(.subheadline)
                }
            }
            Button(action: connect) {
                Label("Conectar ao veículo", systemImage: "dot.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

/// Computador de bordo: distância, tempo, velocidades e combustível de uma viagem.
struct TripCard: View {
    @EnvironmentObject private var model: AppModel
    let stats: TripStats
    /// `true` para a viagem em andamento (mostra as ações de salvar e zerar).
    let isLive: Bool

    @State private var message: String?
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        Card {
            HStack {
                Label(isLive ? "Viagem atual" : "Viagem", systemImage: "road.lanes").font(.headline)
                Spacer()
                if isLive {
                    Menu {
                        Button {
                            Task {
                                let saved = await model.saveTripAndReset()
                                message = saved ? "Viagem salva em Histórico > Viagens." : "Não foi possível salvar a viagem."
                            }
                        } label: {
                            Label("Salvar e começar outra", systemImage: "square.and.arrow.down")
                        }
                        Button(role: .destructive) {
                            model.resetTrip()
                            message = nil
                        } label: {
                            Label("Zerar sem salvar", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .accessibilityLabel("Opções da viagem")
                }
            }
            Text("Início: " + stats.startedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: columns, spacing: 10) {
                TripStat(title: "Distância", value: String(format: "%.1f km", stats.distanceKm), symbol: "point.topleft.down.curvedto.point.bottomright.up")
                TripStat(title: "Tempo ligado", value: durationText(stats.elapsedSeconds), symbol: "clock")
                TripStat(title: "Em movimento", value: durationText(stats.movingSeconds), symbol: "figure.walk.motion")
                TripStat(title: "Vel. média", value: stats.averageSpeed.map { String(format: "%.0f km/h", $0) } ?? "—", symbol: "speedometer")
                TripStat(title: "Média em movimento", value: stats.movingAverageSpeed.map { String(format: "%.0f km/h", $0) } ?? "—", symbol: "gauge.medium")
                TripStat(title: "Vel. máxima", value: String(format: "%.0f km/h", stats.maxSpeed), symbol: "hare")
                TripStat(title: "Combustível (est.)", value: stats.fuelLiters.map { String(format: "%.2f L", $0) } ?? "—", symbol: "fuelpump")
                TripStat(title: "Consumo (est.)", value: stats.kmPerLiter.map { String(format: "%.1f km/L", $0) } ?? "—", symbol: "leaf")
                TripStat(title: "Tanque", value: tankText, symbol: "drop")
            }

            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var tankText: String {
        guard let start = stats.fuelLevelStart, let end = stats.fuelLevelEnd else { return "—" }
        return String(format: "%.0f%% → %.0f%%", start, end)
    }

    private var footnote: String {
        var parts = ["A distância é calculada pela velocidade informada pela ECU; não é o hodômetro do veículo."]
        if stats.fuelLiters == nil {
            parts.append(isLive && model.vehicle.fuelInUse == .unknown
                         ? "Para estimar combustível e consumo, informe nas Configurações o combustível que está no tanque."
                         : "Sem dados suficientes para estimar o combustível nesta viagem.")
        } else {
            parts.append("Combustível e consumo são estimativas, não medições.")
        }
        if stats.fuelLevelStart == nil {
            parts.append("O nível do tanque só aparece se a ECU fornecer o PID 2F.")
        }
        return parts.joined(separator: " ")
    }
}

private struct TripStat: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(title).font(.system(size: 10.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Viagens salvas no histórico.
struct TripsListView: View {
    @EnvironmentObject private var model: AppModel

    private func summary(_ stats: TripStats) -> String {
        var text = String(format: "%.1f km", stats.distanceKm)
        text += " · " + durationText(stats.elapsedSeconds)
        if let average = stats.averageSpeed {
            text += String(format: " · média %.0f km/h", average)
        }
        return text
    }

    var body: some View {
        if model.trips.isEmpty {
            EmptyState(symbol: "road.lanes", title: "Nenhuma viagem salva",
                       message: "A viagem é registrada enquanto o app está conectado ao veículo e é salva ao desconectar, ou pelo menu do cartão \"Viagem atual\" na tela Início.")
        } else {
            List {
                ForEach(model.trips) { record in
                    NavigationLink {
                        ScrollView {
                            VStack(spacing: 12) {
                                TripCard(stats: record.stats, isLive: false)
                                if !record.fuelAssumptions.isEmpty {
                                    Card {
                                        Text("Premissas da estimativa de combustível").font(.subheadline.weight(.semibold))
                                        BulletList(title: "", items: record.fuelAssumptions)
                                    }
                                }
                            }
                            .padding(16)
                        }
                        .background(Color(.systemGroupedBackground))
                        .navigationTitle(record.vehicleTitle)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.stats.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                            Text(summary(record.stats))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let consumption = record.stats.kmPerLiter {
                                Text(String(format: "Consumo estimado: %.1f km/L", consumption))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    let targets = offsets.map { model.trips[$0] }
                    Task { for record in targets { await model.deleteTrip(record) } }
                }
            }
        }
    }
}
