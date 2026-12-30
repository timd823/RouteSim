import RouteSimCore
import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @State private var ddiStatus: String?
    @State private var ddiBusy = false
    @State private var showPairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    LabeledContent("Verbindung", value: engine.connection.title)
                    if let err = engine.lastError {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                    if let r = engine.reported {
                        LabeledContent("iPhone meldet", value: String(format: "%.5f, %.5f", r.coordinate.latitude, r.coordinate.longitude))
                    }
                    if engine.isRunning {
                        LabeledContent("Simulation bestätigt", value: engine.isConfirmed ? "Ja" : "Noch nicht")
                    }
                }

                Section {
                    LabeledContent("Dieses iPhone", value: model.hasPairing ? "Gekoppelt" : "Nicht gekoppelt")
                    Button {
                        model.pairing.start()
                        showPairing = true
                    } label: {
                        Label(model.hasPairing ? "Neu koppeln" : "Mit diesem iPhone koppeln", systemImage: "iphone.radiowaves.left.and.right")
                    }
                    .disabled(!PairingController.isSupported)
                    if model.hasPairing {
                        Button("Kopplung löschen", role: .destructive) { model.removePairing() }
                    }
                } header: {
                    Text("Kopplung")
                } footer: {
                    Text(PairingController.isSupported
                         ? "RouteSim erscheint in den iOS-Einstellungen, du gibst einen Code ein, fertig. Neu koppeln ist nur nötig, wenn die Verbindung trotz LocalDevVPN nicht mehr klappt, zum Beispiel nach dem Ändern des iPhone-Codes."
                         : "Koppeln geht erst ab iOS \(PairingProgress.minimumIOSVersion). Auf diesem iPhone läuft iOS \(UIDevice.current.systemVersion).")
                }

                Section {
                    TextField("Geräte-IP", text: $model.settings.deviceIP)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    LabeledContent("Port") {
                        TextField("automatisch", value: $model.settings.remotePairingPort, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Zuletzt benutzt", value: RemotePairingPort.lastDescription)
                } header: {
                    Text("Netzwerk")
                } footer: {
                    Text("Mit LocalDevVPN ist die IP normalerweise 10.7.0.1. Port auf 0 lassen, dann sucht RouteSim ihn selbst.")
                }

                Section {
                    Button {
                        ddiBusy = true
                        Task {
                            if let m = await engine.checkDDI() { ddiStatus = m ? "Gemountet ✓" : "Nicht gemountet" }
                            else { ddiStatus = engine.lastError }
                            ddiBusy = false
                        }
                    } label: { Label("Status prüfen", systemImage: "magnifyingglass") }
                    Button {
                        ddiBusy = true
                        Task {
                            let ok = await engine.mountDDI { ddiStatus = $0 }
                            ddiStatus = ok ? "Gemountet ✓" : (engine.lastError ?? "Fehlgeschlagen")
                            ddiBusy = false
                        }
                    } label: { Label("Herunterladen & mounten", systemImage: "externaldrive.badge.plus") }
                    if ddiBusy { ProgressView() }
                    if let s = ddiStatus { Text(s).font(.footnote) }
                } header: {
                    Text("Developer Disk Image")
                } footer: {
                    Text("Wird für die Standortsimulation gebraucht und bleibt bis zum nächsten Neustart des iPhones gemountet. Wenn das Mounten hier scheitert, kannst du es einmal mit StikDebug mounten.")
                }

                Section("Einrichtung") {
                    step(1, "Entwicklermodus aktivieren: Einstellungen › Datenschutz & Sicherheit › Entwicklermodus.")
                    step(2, "LocalDevVPN installieren und einschalten.")
                    step(3, "Oben „Mit diesem iPhone koppeln“ tippen und den Code eingeben.")
                    step(4, "Developer Disk Image mounten.")
                    step(5, "Auf der Karte Standort oder Route wählen und starten.")
                }

                Section("Protokoll") {
                    if engine.log.isEmpty { Text("Noch keine Einträge").foregroundStyle(.secondary) }
                    ForEach(Array(engine.log.enumerated().reversed()), id: \.offset) { entry in
                        Text(entry.element).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Verbindung")
            .sheet(isPresented: $showPairing) { PairingView(pairing: model.pairing) }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text("\(n).").bold().frame(width: 22, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }
}
