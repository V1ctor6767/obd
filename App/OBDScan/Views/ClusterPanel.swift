import OBDCore
import SwiftUI

/// Luz de advertência do painel. Cada luz declara de onde vem a informação:
/// da ECU, de um cálculo do app sobre os dados lidos, ou indisponível pelo OBD2 genérico.
struct WarningLamp: Identifiable {
    enum State: Equatable {
        case on(Color)
        case off
        /// Ainda não há dado para decidir.
        case unknown
        /// O OBD2 genérico não dá acesso a esta luz.
        case unavailable
    }

    let id: String
    let title: String
    let symbol: String?
    let text: String?
    let state: State
    /// "ECU" ou "app".
    let source: String

    var caption: String {
        switch state {
        case .on: return "ACESA"
        case .off: return "apagada"
        case .unknown: return "sem dado"
        case .unavailable: return "sem acesso"
        }
    }
}

extension AppModel {

    private func reading(_ pid: UInt8) -> Double? { readings[pid]?.value?.number }

    /// Tensão para o painel: da ECU quando existe, senão a medida pelo adaptador.
    var panelVoltage: Double? { reading(PID.moduleVoltage) ?? adapterVoltage }

    /// Alerta mais grave no momento, para destacar o motor no carro 3D.
    var panelAlertColor: Color? {
        let lit = warningLamps.compactMap { lamp -> Color? in
            if case .on(let color) = lamp.state { return color }
            return nil
        }
        if lit.contains(.red) { return .red }
        return lit.first
    }

    var warningLamps: [WarningLamp] {
        var lamps: [WarningLamp] = []
        let live = link.isConnected && ecuState == .responding

        // Luz de injeção: é a única que a ECU informa diretamente (PID 01).
        var mil = WarningLamp.State.unknown
        if live, let monitors {
            mil = monitors.milOn ? WarningLamp.State.on(.orange) : WarningLamp.State.off
        }
        lamps.append(WarningLamp(id: "mil", title: "Injeção", symbol: "engine.combustion.fill", text: nil, state: mil, source: "ECU"))

        // Temperatura: calculada pelo app a partir do sensor.
        var temperature = WarningLamp.State.unknown
        if live, let coolant = reading(PID.coolantTemp) {
            temperature = coolant >= 108 ? WarningLamp.State.on(.red) : WarningLamp.State.off
        }
        lamps.append(WarningLamp(id: "temp", title: "Temperatura", symbol: "thermometer.high", text: nil, state: temperature, source: "app"))

        // Bateria/carga: calculada pelo app (tensão baixa com o motor em funcionamento).
        var battery = WarningLamp.State.unknown
        if live, let voltage = panelVoltage, let rpm = reading(PID.rpm) {
            battery = (rpm > 400 && voltage < 13.0) ? WarningLamp.State.on(.red) : WarningLamp.State.off
        }
        lamps.append(WarningLamp(id: "battery", title: "Bateria", symbol: "minus.plus.batteryblock.fill", text: nil, state: battery, source: "app"))

        // Códigos de falha lidos nesta sessão.
        var faults = WarningLamp.State.unknown
        if let confirmed = dtcs[.confirmed], confirmed.ecuResponded {
            let pending = dtcs[.pending]?.codes.count ?? 0
            faults = (confirmed.codes.count + pending) > 0 ? WarningLamp.State.on(.orange) : WarningLamp.State.off
        }
        lamps.append(WarningLamp(id: "dtc", title: "Códigos", symbol: "exclamationmark.triangle.fill", text: nil, state: faults, source: "ECU"))

        if supportedPIDs.contains(PID.fuelLevel) {
            var fuel = WarningLamp.State.unknown
            if live, let level = reading(PID.fuelLevel) {
                fuel = level < 12 ? WarningLamp.State.on(.orange) : WarningLamp.State.off
            }
            lamps.append(WarningLamp(id: "fuel", title: "Combustível", symbol: "fuelpump.fill", text: nil, state: fuel, source: "app"))
        }

        // Comunicação com a central.
        var comms = WarningLamp.State.unknown
        if link.isConnected {
            comms = ecuState == .responding ? WarningLamp.State.off : WarningLamp.State.on(.orange)
        }
        lamps.append(WarningLamp(id: "link", title: "Comunicação", symbol: "antenna.radiowaves.left.and.right", text: nil, state: comms, source: "app"))

        // Luzes que dependem de módulos fora do alcance do OBD2 genérico.
        lamps.append(WarningLamp(id: "oil", title: "Óleo", symbol: "drop.fill", text: nil, state: .unavailable, source: "—"))
        lamps.append(WarningLamp(id: "abs", title: "ABS", symbol: nil, text: "ABS", state: .unavailable, source: "—"))
        lamps.append(WarningLamp(id: "airbag", title: "Airbag", symbol: "person.fill", text: nil, state: .unavailable, source: "—"))
        lamps.append(WarningLamp(id: "brake", title: "Freio", symbol: "exclamationmark.circle.fill", text: nil, state: .unavailable, source: "—"))
        return lamps
    }
}

/// Painel de instrumentos: luzes de advertência, conta-giros, velocímetro,
/// temperatura, combustível, tensão e os demais sensores acompanhados.
struct ClusterPanel: View {
    @EnvironmentObject private var model: AppModel

    private static let mainPIDs: Set<UInt8> = [PID.rpm, PID.speed, PID.coolantTemp, PID.moduleVoltage, PID.fuelLevel]
    private let lampColumns = [GridItem(.adaptive(minimum: 58), spacing: 8)]
    private let infoColumns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private func number(_ pid: UInt8) -> Double? { model.status(for: pid)?.value?.number }
    private func label(_ pid: UInt8) -> String? {
        guard let status = model.status(for: pid), status.value == nil else { return nil }
        return status.label
    }

    var body: some View {
        VStack(spacing: 16) {
            LazyVGrid(columns: lampColumns, spacing: 8) {
                ForEach(model.warningLamps) { lamp in
                    LampView(lamp: lamp)
                }
            }

            HStack(spacing: 12) {
                DialGauge(title: "RPM ×1000", unit: "rpm", value: number(PID.rpm), range: 0...7000,
                          majorStep: 1000, minorPerMajor: 4, labelEvery: 1, labelDivisor: 1000,
                          redFrom: 6000, digits: 0, statusText: label(PID.rpm))
                DialGauge(title: "km/h", unit: "km/h", value: number(PID.speed), range: 0...200,
                          majorStep: 20, minorPerMajor: 2, labelEvery: 2, labelDivisor: 1,
                          redFrom: nil, digits: 0, statusText: label(PID.speed))
            }

            HStack(spacing: 10) {
                BarGauge(title: "Motor", symbol: "thermometer.medium", unit: "°C", value: number(PID.coolantTemp),
                         range: 40...120, digits: 0, color: temperatureColor, statusText: label(PID.coolantTemp))
                if model.supportedPIDs.contains(PID.fuelLevel) {
                    BarGauge(title: "Tanque", symbol: "fuelpump.fill", unit: "%", value: number(PID.fuelLevel),
                             range: 0...100, digits: 0, color: .cyan, statusText: label(PID.fuelLevel))
                }
                BarGauge(title: number(PID.moduleVoltage) != nil ? "Tensão (ECU)" : "Tensão (adaptador)",
                         symbol: "bolt.fill", unit: "V", value: model.panelVoltage,
                         range: 10...16, digits: 1, color: .yellow, statusText: nil)
            }

            let others = PIDCatalog.all.filter { !Self.mainPIDs.contains($0.pid) && model.readings[$0.pid]?.value != nil }
            if !others.isEmpty {
                LazyVGrid(columns: infoColumns, spacing: 8) {
                    ForEach(others) { definition in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(definition.shortName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                            Text(displayText(model.readings[definition.pid], pid: definition.pid))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            Text("A luz de injeção vem da ECU. Temperatura, bateria, combustível e comunicação são alertas calculados pelo app com os dados lidos. Óleo, ABS, airbag e freio não são acessíveis pelo OBD2 genérico: aqui ficam apagadas sempre, mesmo que acendam no carro.")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(
            LinearGradient(colors: [Color(red: 0.09, green: 0.11, blue: 0.17), Color(red: 0.02, green: 0.03, blue: 0.06)],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }

    private var temperatureColor: Color {
        guard let value = number(PID.coolantTemp) else { return .gray }
        if value >= 108 { return .red }
        if value < 60 { return .blue }
        return .green
    }
}

private struct LampView: View {
    let lamp: WarningLamp

    private var color: Color {
        switch lamp.state {
        case .on(let color): return color
        case .off: return Color.white.opacity(0.30)
        case .unknown: return Color.white.opacity(0.20)
        case .unavailable: return Color.white.opacity(0.12)
        }
    }

    private var isOn: Bool {
        if case .on = lamp.state { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? color.opacity(0.22) : Color.white.opacity(0.04))
                if lamp.state == .unavailable {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                Group {
                    if let symbol = lamp.symbol {
                        Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                    } else {
                        Text(lamp.text ?? "").font(.system(size: 13, weight: .heavy, design: .rounded))
                    }
                }
                .foregroundStyle(color)
                .shadow(color: isOn ? color : .clear, radius: 7)
            }
            .frame(height: 40)
            Text(lamp.title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(lamp.caption)
                .font(.system(size: 8.5, weight: isOn ? .heavy : .regular))
                .foregroundStyle(isOn ? color : Color.white.opacity(0.4))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lamp.title): \(lamp.caption)")
    }
}

/// Mostrador analógico com ponteiro (270° de curso).
struct DialGauge: View {
    let title: String
    let unit: String
    let value: Double?
    let range: ClosedRange<Double>
    let majorStep: Double
    let minorPerMajor: Int
    let labelEvery: Int
    let labelDivisor: Double
    let redFrom: Double?
    let digits: Int
    let statusText: String?

    private struct Tick: Identifiable {
        let id: Int
        let value: Double
        let major: Bool
        let label: String?
    }

    private var span: Double { range.upperBound - range.lowerBound }

    private func fraction(_ value: Double) -> Double {
        min(max((value - range.lowerBound) / span, 0), 1)
    }

    /// Ângulo em graus a partir do topo, sentido horário.
    private func angle(_ value: Double) -> Double {
        -135 + 270 * fraction(value)
    }

    private var ticks: [Tick] {
        let step = majorStep / Double(minorPerMajor)
        let count = Int((span / step).rounded())
        return (0...count).map { index in
            let major = index % minorPerMajor == 0
            let tickValue = range.lowerBound + Double(index) * step
            var label: String?
            if major, (index / minorPerMajor) % labelEvery == 0 {
                label = String(format: "%.0f", tickValue / labelDivisor)
            }
            return Tick(id: index, value: tickValue, major: major, label: label)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            ZStack {
                // Aro e fundo com volume
                Circle()
                    .fill(AngularGradient(colors: [Color(white: 0.55), Color(white: 0.12), Color(white: 0.45), Color(white: 0.10), Color(white: 0.55)],
                                          center: .center))
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.21), Color(red: 0.02, green: 0.03, blue: 0.05)],
                                         center: .init(x: 0.5, y: 0.35), startRadius: 0, endRadius: size * 0.6))
                    .padding(size * 0.035)

                if let redFrom {
                    Circle()
                        .trim(from: fraction(redFrom) * 0.75, to: 0.75)
                        .stroke(Color.red.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.022))
                        .rotationEffect(.degrees(-225))
                        .padding(size * 0.075)
                }

                ForEach(ticks) { tick in
                    Rectangle()
                        .fill(Color.white.opacity(tick.major ? 0.9 : 0.4))
                        .frame(width: tick.major ? 2 : 1, height: size * (tick.major ? 0.07 : 0.035))
                        .offset(y: -size * (tick.major ? 0.385 : 0.402))
                        .rotationEffect(.degrees(angle(tick.value)))
                }
                ForEach(ticks.filter { $0.label != nil }) { tick in
                    let radians = angle(tick.value) * .pi / 180
                    Text(tick.label ?? "")
                        .font(.system(size: size * 0.085, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .position(x: center.x + size * 0.285 * CGFloat(sin(radians)),
                                  y: center.y - size * 0.285 * CGFloat(cos(radians)))
                }

                Text(title)
                    .font(.system(size: size * 0.062, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .offset(y: -size * 0.14)

                VStack(spacing: 0) {
                    if let value {
                        Text(String(format: "%.\(digits)f", value))
                            .font(.system(size: size * 0.15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text(unit)
                            .font(.system(size: size * 0.058))
                            .foregroundStyle(.white.opacity(0.55))
                    } else {
                        Text(statusText ?? "Sem leitura")
                            .font(.system(size: size * 0.062, weight: .medium))
                            .foregroundStyle(.orange.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .frame(width: size * 0.5)
                    }
                }
                .offset(y: size * 0.24)

                if let value {
                    Capsule()
                        .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.45, blue: 0.15), Color(red: 1.0, green: 0.25, blue: 0.20)],
                                             startPoint: .bottom, endPoint: .top))
                        .frame(width: size * 0.022, height: size * 0.36)
                        .offset(y: -size * 0.15)
                        .rotationEffect(.degrees(angle(value)))
                        .shadow(color: .black.opacity(0.6), radius: 3, x: 1, y: 2)
                        .animation(.easeOut(duration: 0.45), value: value)
                }
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.75), Color(white: 0.15)], center: .init(x: 0.35, y: 0.3),
                                         startRadius: 0, endRadius: size * 0.07))
                    .frame(width: size * 0.10, height: size * 0.10)
            }
            .frame(width: size, height: size)
            .position(center)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(title): \(String(format: "%.\(digits)f", $0)) \(unit)" } ?? "\(title): \(statusText ?? "sem leitura")")
    }
}

/// Indicador em barra para temperatura, combustível e tensão.
struct BarGauge: View {
    let title: String
    let symbol: String
    let unit: String
    let value: Double?
    let range: ClosedRange<Double>
    let digits: Int
    let color: Color
    let statusText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white.opacity(0.6))

            if let value {
                Text(String(format: "%.\(digits)f", value) + " " + unit)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                Text(statusText ?? "Sem leitura")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange.opacity(0.9))
                    .lineLimit(2)
                    .frame(height: 22, alignment: .leading)
            }

            GeometryReader { geometry in
                let fraction = value.map { min(max(($0 - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) } ?? 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.6), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(geometry.size.width * CGFloat(fraction), value == nil ? 0 : 6))
                        .animation(.easeOut(duration: 0.45), value: fraction)
                }
            }
            .frame(height: 7)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
