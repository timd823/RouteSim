import RouteSimCore
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var settings: AppSettings {
        didSet {
            settings.save()
            engine.apply(settings: settings)
        }
    }
    let engine: LocationEngine
    let trips = TripStore()
    let vpn = LocalDevVPN()
    let network = NetworkWatch()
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
        network.onChange = { [weak self] in self?.engine.networkChanged(to: $0, first: $1) }
    }

    // MARK: - Starting

    func startFixed(_ place: Place) {
        trips.change { $0.use(SavedTrip(name: place.name, mode: nil, start: nil, destination: place.saved)) }
        engine.startFixed(place.coordinate)
        turnOnVPN()
    }

    func startRoute(_ trip: SavedTrip) {
        guard let plan = trip.plan else { return }
        trips.change { $0.use(trip) }
        engine.startRoute(plan)
        turnOnVPN()
    }

    /// Speed limits that arrived after the start.
    func roadsLoaded(_ trip: SavedTrip) {
        guard let plan = trip.plan, engine.plan?.path == plan.path else { return }
        engine.adopt(plan)
        trips.change { $0.use(trip) }
    }

    // MARK: - LocalDevVPN

    /// Opens LocalDevVPN if it is off. It connects and returns to RouteSim by itself.
    func turnOnVPN(force: Bool = false) {
        guard force || (settings.autoVPN && hasPairing) else { return }
        // First let the user answer the question about the location.
        guard force || !engine.permissionPending else { return }
        vpn.turnOn(ip: settings.deviceIP) { engine.append($0) }
    }

    func becameActive() {
        vpn.refresh(ip: settings.deviceIP)
        let returned = vpn.cameBack()
        engine.nudge()
        if !returned && engine.isRunning && engine.connection != .connected { turnOnVPN() }
    }
}

@main
struct RouteSimApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    init() {
        // The buttons of the Live Activity can also start the app in the background.
        DriveControl.togglePause = { AppModel.shared.engine.braking.toggle() }
        DriveControl.stop = { await AppModel.shared.engine.stop() }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.engine)
                .environmentObject(model.trips)
                .environmentObject(model.vpn)
                .environmentObject(model.network)
                .onOpenURL { _ in } // LocalDevVPN's way back; becoming active does the rest
                .task {
                    PairingLiveActivity.endAll()
                    DriveLiveActivity.endAll()
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                    model.engine.resumeIfNeeded()
                    if model.engine.isRunning { model.turnOnVPN() }
                }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { model.becameActive() }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @EnvironmentObject var vpn: LocalDevVPN
    @Environment(\.openURL) private var openURL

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
        .alert("LocalDevVPN fehlt", isPresented: $vpn.showMissing) {
            Button("Im App Store ansehen") { openURL(LocalDevVPN.appStore) }
            Button("Später", role: .cancel) {}
        } message: {
            Text("RouteSim erreicht dein iPhone nur über die kostenlose App LocalDevVPN.")
        }
    }
}
