import SwiftUI

/// Goes through the connection step by step and says where it fails.
@MainActor
final class ConnectionCheck: ObservableObject {
    enum Mark: String { case good = "OK", bad = "FEHLER", info = "Info" }

    struct Step: Identifiable {
        let id = UUID()
        let mark: Mark
        let title: String
        let detail: String
    }

    @Published private(set) var steps: [Step] = []
    @Published private(set) var running = false
    @Published private(set) var advice: String?

    /// To send along with a question. Contains no location and no pairing data.
    var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var lines = ["RouteSim \(version), iOS \(UIDevice.current.systemVersion)"]
        for step in steps { lines.append("\(step.mark.rawValue)  \(step.title): \(step.detail)") }
        if let advice { lines.append("=> \(advice)") }
        return lines.joined(separator: "\n")
    }

    func start(model: AppModel) {
        guard !running else { return }
        running = true
        steps = []
        advice = nil
        Task {
            await run(ip: model.settings.deviceIP, manual: model.settings.rpPort, network: model.network,
                      engine: model.engine)
            running = false
        }
    }

    private func add(_ mark: Mark, _ title: String, _ detail: String) {
        withAnimation(.smooth) { steps.append(Step(mark: mark, title: title, detail: detail)) }
    }

    private func run(ip: String, manual: UInt16, network: NetworkWatch, engine: LocationEngine) async {
        if network.cellularDenied {
            add(.bad, "Netz", "Mobile Daten sind für RouteSim ausgeschaltet")
        } else {
            add(network.kind == .offline ? .info : .good, "Netz", network.kind.title)
        }

        let throughVPN = LocalDevVPN.isResponsible(for: ip)
        if throughVPN {
            guard let tunnel = LocalDevVPN.interface(for: ip) else {
                add(.bad, "LocalDevVPN", "Aus")
                advice = "LocalDevVPN einschalten (Tab „Verbindung“) und noch einmal testen."
                return
            }
            add(.good, "LocalDevVPN", "\(tunnel.name), \(tunnel.address)")
        }

        // Which port? The same places the app looks in, but all of them.
        let bonjour = await background { RemotePairingPort.bonjourPort() }
        add(bonjour == nil ? .info : .good, "Bonjour", bonjour.map { "Port \($0)" } ?? "nichts gefunden (ohne WLAN normal)")
        var candidates: [UInt16] = []
        for port in [manual > 0 ? manual : nil, RemotePairingPort.remembered, bonjour, RemotePairingPort.fallback] {
            if let port, !candidates.contains(port) { candidates.append(port) }
        }
        var working: UInt16?
        for port in candidates {
            let tunnel = await background { rs_port_check(ip, port, 1, 2000) }
            let normal = await background { rs_port_check(ip, port, 0, 2000) }
            let ok = tunnel == RS_PORT_OK || normal == RS_PORT_OK
            if ok, working == nil { working = port }
            add(ok ? .good : .info, "Port \(port)",
                (throughVPN ? "über LocalDevVPN: \(Self.text(tunnel)), " : "") + "normaler Weg: \(Self.text(normal))")
        }
        if working == nil, throughVPN {
            let found = await background { RemotePairingPort.search(ip: ip, wait: 50, force: true) }
            add(found == nil ? .bad : .good, "Portsuche", found.map { "Port \($0)" } ?? "kein Dienst gefunden")
            working = found
        }

        guard let working else {
            advice = network.kind == .wifi
                ? "Der iPhone-Dienst antwortet nicht. Ist der Entwicklermodus an? Sonst iPhone neu starten."
                : "Mobile Daten im Kontrollzentrum kurz ausschalten und in RouteSim starten. Sobald „Jetzt wieder einschalten“ erscheint, wieder einschalten."
            return
        }
        if manual > 0, manual != working {
            add(.bad, "Eingestellter Port", "\(manual) antwortet nicht, \(working) schon")
            advice = "Unter „Netzwerk“ den Port auf 0 stellen."
            return
        }

        if let mounted = await engine.checkDDI() {
            add(.good, "Kopplung", "Verbindung klappt")
            add(mounted ? .good : .bad, "Disk Image", mounted ? "Gemountet" : "Nicht gemountet")
            if !mounted {
                advice = "„Disk Image jetzt mounten“ antippen. Dafür braucht RouteSim einmal Internet."
            } else if network.cellularDenied {
                advice = "Einstellungen › Mobilfunk: RouteSim einschalten, sonst laden Karte und Routen ohne WLAN nicht."
            } else {
                advice = "Alles in Ordnung."
            }
        } else {
            add(.bad, "Kopplung", engine.lastError ?? "Verbindung fehlgeschlagen")
            advice = "Der Dienst ist erreichbar, aber die Verbindung klappt nicht. Hilft ein neuer Versuch nicht, neu koppeln."
        }
    }

    private func background<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    private static func text(_ result: Int32) -> String {
        switch result {
        case RS_PORT_OK: return "antwortet"
        case RS_PORT_REFUSED: return "geschlossen"
        case RS_PORT_TIMEOUT: return "keine Antwort"
        case RS_PORT_OTHER_SERVICE: return "anderer Dienst"
        case RS_PORT_NO_TUNNEL: return "kein Tunnel"
        default: return "Fehler"
        }
    }
}

struct ConnectionCheckView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var check = ConnectionCheck()

    var body: some View {
        Form {
            Section {
                ForEach(check.steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: icon(step.mark)).foregroundStyle(color(step.mark))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title)
                            Text(step.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if check.running {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Prüfe… das kann bis zu einer Minute dauern").foregroundStyle(.secondary)
                    }
                }
                if let advice = check.advice {
                    Text(advice).font(.subheadline.weight(.semibold))
                }
            }
            .listRowBackground(Theme.row)
            if !check.running {
                Section {
                    Button { check.start(model: model) } label: { Label("Noch einmal testen", systemImage: "arrow.clockwise") }
                    ShareLink(item: check.report) { Label("Ergebnis teilen", systemImage: "square.and.arrow.up") }
                } footer: {
                    Text("Das Ergebnis enthält weder Standort noch Kopplungsdaten.")
                }
                .listRowBackground(Theme.row)
            }
        }
        .backdrop(Theme.accent)
        .navigationTitle("Verbindung testen")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if check.steps.isEmpty { check.start(model: model) } }
    }

    private func icon(_ mark: ConnectionCheck.Mark) -> String {
        switch mark {
        case .good: return "checkmark.circle.fill"
        case .bad: return "xmark.octagon.fill"
        case .info: return "info.circle"
        }
    }

    private func color(_ mark: ConnectionCheck.Mark) -> Color {
        switch mark {
        case .good: return .green
        case .bad: return .red
        case .info: return .secondary
        }
    }
}
