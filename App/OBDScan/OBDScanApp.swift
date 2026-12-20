import SwiftUI

@main
struct OBDScanApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Color(red: 0.21, green: 0.78, blue: 1.0))
                .task { await model.bootstrap() }
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Início", systemImage: "house.fill") }
            SensorsView()
                .tabItem { Label("Sensores", systemImage: "gauge.medium") }
            FaultsView()
                .tabItem { Label("Falhas", systemImage: "exclamationmark.triangle.fill") }
            AnalysisView()
                .tabItem { Label("Análise", systemImage: "stethoscope") }
            HistoryView()
                .tabItem { Label("Histórico", systemImage: "clock.arrow.circlepath") }
        }
    }
}
