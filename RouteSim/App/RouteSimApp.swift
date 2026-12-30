import RouteSimCore
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            settings.save()
            engine.apply(settings: settings)
        }
    }
    let engine: LocationEngine
    @Published private(set) var hasPairing = PairingStore.exists
    /// "Mit diesem iPhone koppeln"
    private(set) lazy var pairing = PairingController(engine: engine) { [weak self] in
        self?.hasPairing = true
        self?.engine.pairingChanged()
    }

    func removePairing() {
        PairingStore.remove()
        hasPairing = false
    }

    init() {
        let s = AppSettings.load()
        settings = s
        engine = LocationEngine(settings: s)
    }
}

@main
struct RouteSimApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.engine)
                .task {
                    PairingLiveActivity.endAll()
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                    model.engine.resumeIfNeeded()
                }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { model.engine.nudge() }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine

    var body: some View {
        TabView {
            MapScreen()
                .tabItem { Label("Karte", systemImage: "map") }
            ConnectionView()
                .tabItem { Label("Verbindung", systemImage: engine.connection.isProblem ? "exclamationmark.triangle" : "antenna.radiowaves.left.and.right") }
            SettingsView()
                .tabItem { Label("Einstellungen", systemImage: "gearshape") }
        }
        .tint(Theme.accent)
    }
}
