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
            .onChange(of: engine.plan?.name) { gpxURL = nil }
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            Toggle(isOn: $model.settings.speedLimits) { Label("Echte Tempolimits", systemImage: "gauge.with.dots.needle.50percent") }
            Toggle(isOn: $model.settings.trafficLights) { Label("Rote Ampeln", systemImage: "light.beacon.max") }
                .disabled(!model.settings.speedLimits)
        } header: {
            Text("Auto")
        } footer: {
            Text("Das Auto hält sich an 30, 50, Landstraße und Autobahn aus OpenStreetMap. Der Regler auf der Karte ist dann dein Höchsttempo.")
        }

        Section {
            Toggle(isOn: $model.settings.trainTimetable) { Label("Nach Fahrplanzeit fahren", systemImage: "calendar.badge.clock") }
            if !model.settings.trainTimetable {
                Stepper(value: $model.settings.trainDwell, in: 5...300, step: 5) {
                    Label("Halt am Bahnhof: \(Int(model.settings.trainDwell)) s", systemImage: "timer")
                }
            }
            Stepper(value: $model.settings.trainSearchRadius, in: 200...2000, step: 100) {
                Label("Bahnhofssuche: \(model.settings.trainSearchRadius) m", systemImage: "scope")
            }
        } header: {
            Text("Zug")
        } footer: {
            Text("An: Der Zug fährt zur echten Uhrzeit ab und hält so lange wie im Fahrplan. Aus: Er fährt sofort los, mit deinem Tempo.")
        }

        Section {
            Toggle(isOn: $model.settings.liveActivity) { Label("Dynamic Island & Sperrbildschirm", systemImage: "platter.filled.top.iphone") }
            Toggle(isOn: $model.settings.sendSpeed) { Label("Tempo an Apps melden (km/h)", systemImage: "speedometer") }
            Toggle(isOn: $model.settings.naturalSpeedVariation) { Label("Natürliche Schwankung", systemImage: "waveform.path") }
            Picker(selection: $model.settings.endBehavior) {
                ForEach(EndBehavior.allCases) { Text($0.title).tag($0) }
            } label: { Label("Nach Ankunft", systemImage: "flag.checkered") }
            VStack(alignment: .leading) {
                Label("Kurven: \(curveLabel)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Slider(value: $model.settings.curveFactor, in: 0.5...1.6, step: 0.1)
                    .accessibilityLabel("Kurventempo")
            }
        } header: {
            Text("Fahrt")
        } footer: {
            Text("Dynamic Island und Sperrbildschirm zeigen nur Auto- und Zugfahrten; die Knöpfe dort gehen nur bei entsperrtem iPhone. „Tempo an Apps melden“ braucht iOS 27.")
        }

        Section {
            Toggle(isOn: $model.settings.autoVPN) { Label("LocalDevVPN automatisch einschalten", systemImage: "network") }
            Toggle(isOn: $model.settings.autoMountDDI) { Label("Disk Image automatisch mounten", systemImage: "externaldrive.badge.checkmark") }
            Toggle(isOn: $model.settings.autoResume) { Label("Nach App-Neustart fortsetzen", systemImage: "arrow.clockwise") }
            Toggle(isOn: $model.settings.notifyOnConnectionLoss) { Label("Mitteilung bei Verbindungsverlust", systemImage: "bell") }
        } header: {
            Text("Automatik")
        } footer: {
            Text("Die Simulation endet nie von selbst, nur wenn du auf Stopp tippst. Bricht die Verbindung ab, verbindet RouteSim endlos neu. Für die Nacht: RouteSim nicht aus dem App-Umschalter wischen und automatische iOS-Updates ausschalten, denn ein Neustart des iPhones beendet jede Simulation.")
        }

        Section {
            DisclosureGroup("Erweitert") {
                Toggle("Im Hintergrund wach halten (stilles Audio)", isOn: $model.settings.backgroundAudio)
                Stepper(String(format: "Update während der Fahrt: %.1f s", locale: .current, model.settings.updateInterval),
                        value: $model.settings.updateInterval, in: 0.5...5, step: 0.5)
                Stepper(String(format: "Auffrischen fester Standort: %.0f s", model.settings.keepAliveInterval),
                        value: $model.settings.keepAliveInterval, in: 1...30, step: 1)
            }
        }

        Section {
            LabeledContent("Gilt für", value: "Alle Apps")
        } footer: {
            Text("iOS kennt nur einen Standort für das ganze iPhone. Einzelne Apps auszuwählen ist ohne Jailbreak nicht möglich.")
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
            Text("Fahrpläne: Transitous (transitous.org) mit Daten der Verkehrsunternehmen. Zugstrecken und Tempolimits: © OpenStreetMap-Mitwirkende (ODbL). Geräteverbindung: idevice (MIT).")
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
        let xml = GPX.export(plan: plan, profile: model.settings.profile(for: plan))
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
