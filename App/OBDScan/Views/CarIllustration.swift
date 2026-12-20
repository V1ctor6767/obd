import SwiftUI

/// Ilustração vetorial genérica de um sedã compacto, usada quando o usuário ainda
/// não escolheu uma foto do próprio veículo. Não reproduz o desenho de nenhum modelo.
struct CarIllustration: View {
    var bodyColor = Color(red: 0.78, green: 0.80, blue: 0.84)

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let wheel = width * 0.17
            ZStack {
                Ellipse()
                    .fill(Color.black.opacity(0.35))
                    .frame(width: width * 0.94, height: height * 0.12)
                    .position(x: width * 0.5, y: height * 0.93)
                    .blur(radius: 4)
                CarBodyShape()
                    .fill(LinearGradient(colors: [bodyColor, bodyColor.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                CarBodyShape()
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                CarWindowShape()
                    .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.32), Color(red: 0.07, green: 0.10, blue: 0.16)],
                                         startPoint: .top, endPoint: .bottom))
                // Coluna central e friso lateral
                Rectangle()
                    .fill(bodyColor.opacity(0.9))
                    .frame(width: width * 0.014, height: height * 0.24)
                    .position(x: width * 0.475, y: height * 0.335)
                Rectangle()
                    .fill(Color.black.opacity(0.18))
                    .frame(width: width * 0.62, height: 1)
                    .position(x: width * 0.5, y: height * 0.60)
                // Farol e lanterna
                Capsule()
                    .fill(Color(red: 1.0, green: 0.93, blue: 0.62))
                    .frame(width: width * 0.05, height: height * 0.06)
                    .position(x: width * 0.935, y: height * 0.555)
                Capsule()
                    .fill(Color(red: 0.86, green: 0.16, blue: 0.16))
                    .frame(width: width * 0.035, height: height * 0.07)
                    .position(x: width * 0.045, y: height * 0.545)
                ForEach([0.21, 0.78], id: \.self) { x in
                    ZStack {
                        Circle().fill(Color(red: 0.06, green: 0.06, blue: 0.07))
                        Circle().fill(Color(red: 0.62, green: 0.64, blue: 0.68)).padding(wheel * 0.22)
                        Circle().fill(Color(red: 0.20, green: 0.21, blue: 0.23)).padding(wheel * 0.40)
                    }
                    .frame(width: wheel, height: wheel)
                    .position(x: width * x, y: height * 0.76)
                }
            }
        }
        .aspectRatio(2.6, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private func point(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
}

private struct CarBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: point(rect, 0.03, 0.76))
        path.addLine(to: point(rect, 0.025, 0.56))
        path.addQuadCurve(to: point(rect, 0.07, 0.47), control: point(rect, 0.03, 0.48))
        path.addLine(to: point(rect, 0.21, 0.45))
        path.addQuadCurve(to: point(rect, 0.37, 0.20), control: point(rect, 0.29, 0.24))
        path.addLine(to: point(rect, 0.57, 0.19))
        path.addQuadCurve(to: point(rect, 0.74, 0.44), control: point(rect, 0.66, 0.24))
        path.addQuadCurve(to: point(rect, 0.94, 0.52), control: point(rect, 0.88, 0.45))
        path.addQuadCurve(to: point(rect, 0.975, 0.64), control: point(rect, 0.975, 0.55))
        path.addLine(to: point(rect, 0.97, 0.76))
        path.closeSubpath()
        return path
    }
}

private struct CarWindowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: point(rect, 0.265, 0.45))
        path.addQuadCurve(to: point(rect, 0.385, 0.245), control: point(rect, 0.32, 0.27))
        path.addLine(to: point(rect, 0.56, 0.235))
        path.addQuadCurve(to: point(rect, 0.69, 0.44), control: point(rect, 0.635, 0.28))
        path.closeSubpath()
        return path
    }
}
