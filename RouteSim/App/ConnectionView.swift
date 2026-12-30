import RouteSimCore
import SwiftUI
import UniformTypeIdentifiers

struct ConnectionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @State private var importing = false
    @State private var importError: String?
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
                    Button {
                        model.pairing.start()
                        showPairing = true
                    } label: { Label("Mit diesem iPhone koppeln", systemImage: "iphone.radiowaves.left.and.right") }
                        .disabled(!PairingController.isSupported)
                    if let backup = model.pairingBackupKind {
                        Button("Zur vorherigen Kopplung wechseln (\(backup))") { model.switchPairing() }
                    }
                } header: {
                    Text("Koppeln per Code")
                } footer: {
                    Text(PairingController.isSupported
                         ? "Ganz ohne Computer und ohne Datei: RouteSim erscheint in den iOS-Einstellungen, du gibst einen Code ein, fertig. Eine vorhandene Pairing-Datei bleibt als Sicherungskopie erhalten."
                         : "Geht erst ab iOS \(PairingProgress.minimumIOSVersion). Auf diesem iPhone läuft iOS \(UIDevice.current.systemVersion). Bitte stattdessen unten eine Pairing-Datei importieren.")
                }

                Section {
                    LabeledContent("Pairing-Datei", value: model.hasPairing ? (model.pairingKind ?? "Importiert") : "Fehlt")
                    Button(model.hasPairing ? "Pairing-Datei ersetzen" : "Pairing-Datei importieren") { importing = true }
                    if model.hasPairing {
                        Button("Pairing-Datei löschen", role: .destructive) { model.removePairing() }
                    }
                    if let e = importError { Text(e).font(.footnote).foregroundStyle(.red) }
                    TextField("Geräte-IP", text: $model.settings.deviceIP)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if model.pairingIsRemote {
                        LabeledContent("Pairing-Port") {
                            TextField("automatisch", value: $model.settings.remotePairingPort, format: .number.grouping(.never))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Zuletzt benutzt", value: RemotePairingPort.lastDescription)
                    }
                } header: {
                    Text("Gerät")
                } footer: {
                    Text("Mit LocalDevVPN ist die IP normalerweise 10.7.0.1.\n\nAus StikDebug: Einstellungen › Pair a Device › Pair iPhone or iPad, danach „Export Pairing File“ tippen und im Teilen-Menü RouteSim wählen – die Datei wird automatisch übernommen. Klassische Pairing-Dateien (iloader, jitterbugpair, SideStore) funktionieren ebenfalls. Pairing-Port leer bzw. 0 lassen, dann sucht RouteSim ihn selbst (wie StikDebug).")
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
                    step(3, "Oben „Mit diesem iPhone koppeln“ tippen (ab iOS 27). Oder eine Pairing-Datei holen: in StikDebug „Export Pairing File“ › RouteSim, oder oben importieren.")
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
            .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .xml, .data, .item]) { result in
                switch result {
                case .success(let url):
                    importError = model.importPairing(from: url) ? nil : model.importMessage
                    if importError != nil { model.importMessage = nil }
                case .failure(let e):
                    importError = e.localizedDescription
                }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text("\(n).").bold().frame(width: 22, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }
}
