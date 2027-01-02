import RouteSimCore
import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @EnvironmentObject var vpn: LocalDevVPN
    @EnvironmentObject var network: NetworkWatch
    @State private var ddiStatus: String?
    @State private var busy = false
    @State private var confirmRemove = false
    @State private var showPairing = false
    @State private var ip = ""
    @FocusState private var editingIP: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section { hero }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                Group { sections }
                    .listRowBackground(Theme.row)
            }
            .backdrop(heroColor)
            .navigationTitle("Verbindung")
            .task {
                while !Task.isCancelled {
                    vpn.refresh(ip: model.settings.deviceIP)
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .sheet(isPresented: $showPairing) { PairingView(pairing: model.pairing) }
        }
    }

    // MARK: Header

    private var heroColor: Color {
        if engine.connection.isProblem { return .red }
        if engine.connection == .connected { return .green }
        return model.hasPairing ? Theme.accent : .orange
    }

    private var heroTitle: String {
        if engine.isRunning { return engine.connection.title }
        return model.hasPairing ? "Bereit" : "Noch nicht gekoppelt"
    }

    private var heroText: String {
        if engine.connection.isProblem {
            return vpn.isOn ? "RouteSim versucht es weiter. „Verbindung testen“ zeigt, woran es liegt."
                            : "LocalDevVPN ist aus. RouteSim versucht es weiter."
        }
        if engine.isRunning {
            return engine.connection == .connected ? "Der simulierte Standort ist aktiv." : "Einen Moment…"
        }
        return model.hasPairing ? "Wähle auf der Karte einen Ort oder eine Route."
                                : "Kopple dieses iPhone einmal, dann kann es losgehen."
    }

    private var heroIcon: String {
        if engine.connection.isProblem { return "wifi.exclamationmark" }
        if engine.isRunning { return "location.fill" }
        return model.hasPairing ? "checkmark" : "iphone.radiowaves.left.and.right"
    }

    private var hero: some View {
        HStack(spacing: 16) {
            IconBadge(systemImage: heroIcon, color: heroColor, size: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(heroTitle).font(.title3.bold())
                Text(heroText).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .glassCard()
    }

    // MARK: Sections

    @ViewBuilder
    private var sections: some View {
        if !model.hasPairing { setupSection }
        if let step = engine.mobileStep {
            Section { MobileDataCard(step: step) }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }

        Section("Status") {
            statusRow("Kopplung", model.hasPairing ? "Gekoppelt" : "Fehlt", ok: model.hasPairing, icon: "iphone.radiowaves.left.and.right")
            HStack {
                statusRow("LocalDevVPN", vpn.isOn ? "An" : "Aus", ok: vpn.isOn, icon: "network")
                if !vpn.isOn {
                    Button("Einschalten") { model.turnOnVPN(force: true) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                }
            }
            statusRow("Netz", network.cellularDenied ? "Mobile Daten aus" : network.kind.title,
                      ok: network.kind != .offline && network.kind != .unknown,
                      icon: network.kind == .cellular ? "antenna.radiowaves.left.and.right" : "wifi")
            if network.cellularDenied {
                Text("Mobile Daten sind für RouteSim aus: Einstellungen › Mobilfunk › RouteSim einschalten.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            statusRow("Disk Image", engine.setup != nil ? "Wird eingerichtet…"
                      : engine.connection == .connected ? Self.mountedText : ddiStatus ?? "Automatisch",
                      ok: engine.connection == .connected || ddiStatus == Self.mountedText, icon: "externaldrive.fill")
            if let setup = engine.setup {
                Text(setup).font(.headline).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
            }
            if engine.isRunning, let r = engine.reported {
                LabeledContent("iPhone meldet", value: String(format: "%.5f, %.5f", r.coordinate.latitude, r.coordinate.longitude))
                LabeledContent("Tempo für Apps", value: engine.reportedSpeedKmh.map { "\(Int($0.rounded())) km/h" } ?? "keins")
                LabeledContent("Simulation bestätigt", value: engine.isConfirmed ? "Ja" : "Noch nicht")
            }
            if let err = engine.lastError {
                Text(err).font(.footnote).foregroundStyle(.red)
            }
        }

        Section {
            Button {
                model.pairing.start()
                showPairing = true
            } label: {
                Label(model.hasPairing ? "Neu koppeln" : "Mit diesem iPhone koppeln", systemImage: "iphone.radiowaves.left.and.right")
            }
            .disabled(!PairingController.isSupported)
            if model.hasPairing {
                NavigationLink { ConnectionCheckView() } label: { Label("Verbindung testen", systemImage: "stethoscope") }
                Button {
                    ddiStatus = "Prüfe…"
                    run { await engine.mountDDI { ddiStatus = $0 } ? Self.mountedText : "Fehlgeschlagen" }
                } label: { Label("Disk Image jetzt mounten", systemImage: "externaldrive.badge.plus") }
                .disabled(busy || engine.setup != nil)
                if !engine.isRunning {
                    Button {
                        run {
                            await engine.restoreRealLocation()
                            return nil
                        }
                    } label: { Label("Echten Standort wiederherstellen", systemImage: "location.slash") }
                    .disabled(busy)
                }
                Button(role: .destructive) { confirmRemove = true } label: { Label("Kopplung löschen", systemImage: "trash") }
                    .confirmationDialog("Kopplung wirklich löschen?", isPresented: $confirmRemove, titleVisibility: .visible) {
                        Button("Löschen", role: .destructive) { model.removePairing() }
                    }
            }
        } header: {
            Text("Aktionen")
        } footer: {
            Text(PairingController.isSupported
                 ? "LocalDevVPN und das Disk Image richtet RouteSim beim Start selbst ein. Neu koppeln ist nur nötig, wenn trotz LocalDevVPN nichts mehr geht, zum Beispiel nach dem Ändern des iPhone-Codes."
                 : "Koppeln geht erst ab iOS \(PairingProgress.minimumIOSVersion). Auf diesem iPhone läuft iOS \(UIDevice.current.systemVersion).")
        }

        Section {
            DisclosureGroup("Netzwerk") {
                // Takes effect when the input is finished, not with every key.
                TextField("Geräte-IP", text: $ip)
                    .focused($editingIP)
                    .onSubmit(saveIP)
                    .onChange(of: editingIP) { _, editing in if !editing { saveIP() } }
                    .onAppear { ip = model.settings.deviceIP }
                    .onDisappear(perform: saveIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                LabeledContent("Port") {
                    TextField("automatisch", value: $model.settings.remotePairingPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Zuletzt benutzt", value: RemotePairingPort.lastDescription)
                Text("Mit LocalDevVPN ist die IP normalerweise 10.7.0.1. Port auf 0 lassen, dann sucht RouteSim ihn selbst.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            DisclosureGroup("Protokoll") {
                if engine.log.isEmpty { Text("Noch keine Einträge").foregroundStyle(.secondary) }
                ForEach(Array(engine.log.enumerated().reversed()), id: \.offset) { entry in
                    Text(entry.element).font(.caption.monospaced())
                }
            }
        }
    }

    private var setupSection: some View {
        Section("Einrichtung") {
            step(1, "Entwicklermodus einschalten: Einstellungen › Datenschutz & Sicherheit › Entwicklermodus.")
            step(2, "LocalDevVPN installieren.")
            step(3, "Unten auf „Mit diesem iPhone koppeln“ tippen und den Code eingeben.")
            step(4, "Auf der Karte Ort oder Route wählen und starten. Den Rest macht RouteSim.")
        }
    }

    private func saveIP() {
        let new = ip.trimmingCharacters(in: .whitespaces)
        var address = in_addr()
        guard inet_pton(AF_INET, new, &address) == 1 else {
            ip = model.settings.deviceIP
            return
        }
        if new != model.settings.deviceIP { model.settings.deviceIP = new }
    }

    private static let mountedText = "Gemountet"

    /// The result is the state of the disk image, nil when the work has nothing to do with it.
    private func run(_ work: @escaping () async -> String?) {
        busy = true
        Task {
            if let status = await work() { ddiStatus = status }
            busy = false
        }
    }

    private func statusRow(_ title: String, _ value: String, ok: Bool, icon: String) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: icon, color: ok ? .green : .gray, size: 30)
            Text(title)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .animation(.smooth, value: ok)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text("\(n).").bold().frame(width: 22, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }
}
