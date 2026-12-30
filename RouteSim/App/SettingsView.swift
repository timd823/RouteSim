import RouteSimCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @State private var gpxURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                Group { sections }
                    .listRowBackground(Theme.row)
            }
            .backdrop(.purple)
            .navigationTitle("Einstellungen")
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            LabeledContent("Gilt für", value: "Alle Apps")
        } header: {
            Text("Welche Apps den Standort sehen")
        } footer: {
            Text("iOS bietet für die Standortsimulation nur einen gerätweiten Standort. Jede App (Karten, Snapchat usw.) sieht deshalb denselben simulierten Ort. Eine Auswahl einzelner Apps ist ohne Jailbreak technisch nicht möglich. Wenn du in einer App deinen echten Standort brauchst, tippe auf Stopp.")
        }

        Section {
            Picker("Am Routenende", selection: $model.settings.endBehavior) {
                ForEach(EndBehavior.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading) {
                Text("Kurven: \(curveLabel)")
                Slider(value: $model.settings.curveFactor, in: 0.5...1.6, step: 0.1)
            }
            Toggle("Tempo an Apps melden (km/h)", isOn: $model.settings.sendSpeed)
            Toggle("Natürliche Tempo-Schwankung", isOn: $model.settings.naturalSpeedVariation)
            Stepper("Halt am Bahnhof: \(Int(model.settings.trainDwell)) s", value: $model.settings.trainDwell, in: 5...300, step: 5)
            Stepper("Suchradius Bahnhof: \(model.settings.trainSearchRadius) m", value: $model.settings.trainSearchRadius, in: 200...2000, step: 100)
        } header: {
            Text("Fahrverhalten")
        } footer: {
            Text("In Kurven wird automatisch gebremst, an jeder Station hält der Zug bis 0 km/h und beschleunigt danach wieder. „Tempo an Apps melden“ braucht iOS 27; dann zeigen Navigations- und Tacho-Apps km/h an. Falls dein iPhone das nicht annimmt, läuft der Standort ohne Tempo weiter.")
        }

        Section {
            Stepper(String(format: "Update während der Fahrt: %.1f s", model.settings.updateInterval),
                    value: $model.settings.updateInterval, in: 0.5...5, step: 0.5)
            Stepper(String(format: "Auffrischen fester Standort: %.0f s", model.settings.keepAliveInterval),
                    value: $model.settings.keepAliveInterval, in: 1...30, step: 1)
            Toggle("Im Hintergrund wach halten (stilles Audio)", isOn: $model.settings.backgroundAudio)
            Toggle("Nach App-Neustart automatisch fortsetzen", isOn: $model.settings.autoResume)
            Toggle("Mitteilung bei Verbindungsverlust", isOn: $model.settings.notifyOnConnectionLoss)
        } header: {
            Text("Stabilität")
        } footer: {
            Text("RouteSim beendet die Simulation nie von selbst. Bricht die Verbindung ab, wird endlos neu verbunden, bis du auf Stopp tippst. Wird die App von iOS beendet oder weggewischt, setzt sie die letzte Sitzung beim nächsten Öffnen fort.")
        }

        Section("Export") {
            if let plan = engine.plan {
                Button("Aktuelle Route als GPX erstellen") {
                    gpxURL = exportGPX(plan)
                }
                if let url = gpxURL {
                    ShareLink(item: url) { Label("GPX teilen", systemImage: "square.and.arrow.up") }
                }
            } else {
                Text("Starte eine Route, um sie als GPX zu exportieren.").foregroundStyle(.secondary)
            }
        }

        Section("Info") {
            LabeledContent("Version", value: version)
            Text("Fahrpläne: Transitous (transitous.org) mit Daten der Verkehrsunternehmen. Zugstrecken: © OpenStreetMap-Mitwirkende (ODbL). Geräteverbindung: idevice (MIT).")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (Build \(info?["CFBundleVersion"] ?? "?"))"
    }

    private var curveLabel: String {
        switch model.settings.curveFactor {
        case ..<0.8: return "vorsichtig"
        case ..<1.2: return "normal"
        default: return "sportlich"
        }
    }

    private func exportGPX(_ plan: RoutePlan) -> URL? {
        let xml = GPX.export(plan: plan, profile: model.settings.profile(for: plan.mode))
        let safe = plan.name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe.isEmpty ? "route" : safe).gpx")
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            engine.append("GPX-Export: \(error.localizedDescription)")
            return nil
        }
    }
}
