import Foundation
import Network

/// Knows whether the iPhone is online over Wi-Fi or mobile data (LocalDevVPN itself does not count).
@MainActor
final class NetworkWatch: ObservableObject {
    enum Kind: Equatable {
        case unknown, wifi, cellular, offline, other

        var title: String {
            switch self {
            case .unknown: return "Unbekannt"
            case .wifi: return "WLAN"
            case .cellular: return "Mobile Daten"
            case .offline: return "Offline"
            case .other: return "Anderes Netz"
            }
        }
    }

    @Published private(set) var kind = Kind.unknown
    /// "Mobile Daten" is switched off for RouteSim in the iOS settings.
    @Published private(set) var cellularDenied = false
    /// The second value is true when the network is known for the first time.
    var onChange: ((Kind, Bool) -> Void)?

    private let monitor = NWPathMonitor()

    init() {
        #if targetEnvironment(simulator)
        if let file = SimulatedPhone.networkFile {
            follow(file)
            return
        }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: Kind
            if path.status != .satisfied {
                kind = .offline
            } else if path.usesInterfaceType(.wifi) {
                kind = .wifi
            } else if path.usesInterfaceType(.cellular) {
                kind = .cellular
            } else {
                kind = .other
            }
            let denied = path.status != .satisfied && path.unsatisfiedReason == .cellularDenied
            Task { @MainActor in self?.update(kind, denied: denied) }
        }
        monitor.start(queue: DispatchQueue(label: "routesim.network"))
    }

    deinit { monitor.cancel() }

    #if targetEnvironment(simulator)
    private func follow(_ file: String) {
        Task { [weak self] in
            while let self {
                let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
                self.update(text.hasPrefix("cellular") ? .cellular : text.hasPrefix("offline") ? .offline : .wifi, denied: false)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
    #endif

    private func update(_ new: Kind, denied: Bool) {
        if cellularDenied != denied { cellularDenied = denied }
        guard new != kind else { return }
        let first = kind == .unknown
        kind = new
        onChange?(new, first)
    }
}

#if targetEnvironment(simulator)
/// The test in Tests/Simulation runs the app in the iOS simulator against a stand-in for the
/// iPhone's services. This code is not part of the app on a real iPhone.
enum SimulatedPhone {
    /// Contains "wifi", "cellular" or "offline".
    static let networkFile = ProcessInfo.processInfo.environment["ROUTESIM_TEST_NETWORK"]
    static var hasVPN: Bool { networkFile != nil }
    /// How many times faster the clock of the simulation runs.
    static let timeLapse = ProcessInfo.processInfo.environment["ROUTESIM_TEST_TIMELAPSE"].flatMap(Double.init) ?? 1
}
#endif
