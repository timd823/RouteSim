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
    @Published var hasPairing = PairingStore.exists
    @Published var pairingKind = PairingStore.kindDescription
    /// Shown after a pairing file arrived via "Teilen"/"Öffnen in" (e.g. StikDebug export).
    @Published var importMessage: String?

    /// Imports a pairing file from the file picker or from another app.
    @discardableResult
    func importPairing(from url: URL) -> Bool {
        do {
            try PairingStore.importFile(from: url)
            hasPairing = true
            pairingKind = PairingStore.kindDescription
            RemotePairingPort.invalidate()
            engine.append("Pairing-Datei importiert: \(pairingKind ?? "?")")
            engine.nudge()
            importMessage = "Pairing-Datei übernommen (\(pairingKind ?? "?"))."
            return true
        } catch {
            importMessage = "Pairing-Datei abgelehnt: \(error.localizedDescription)"
            return false
        }
    }

    func removePairing() {
        PairingStore.remove()
        hasPairing = false
        pairingKind = nil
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
                .onOpenURL { url in
                    // "Export Pairing File" in StikDebug → share to RouteSim lands here.
                    if url.isFileURL { model.importPairing(from: url) }
                }
                .alert("Pairing-Datei", isPresented: Binding(
                    get: { model.importMessage != nil },
                    set: { if !$0 { model.importMessage = nil } }
                )) {
                    Button("OK", role: .cancel) { model.importMessage = nil }
                } message: {
                    Text(model.importMessage ?? "")
                }
                .task {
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
    }
}
