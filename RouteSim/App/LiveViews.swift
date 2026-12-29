import MapKit
import RouteSimCore
import SwiftUI

/// Shown on the map while a simulation runs.
struct LiveHUD: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @State private var stopping = false

    var body: some View {
        VStack(spacing: 10) {
            statusRow
            if let sample = engine.sample, let plan = engine.plan {
                routeInfo(sample: sample, plan: plan)
                liveSpeed(mode: plan.mode)
                HStack {
                    Button {
                        engine.braking.toggle()
                    } label: {
                        Label(engine.braking ? "Weiterfahren" : "Bremsen & halten",
                              systemImage: engine.braking ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(engine.braking ? .green : .orange)
                    stopButton
                }
            } else {
                if let c = fixedCoordinate {
                    Text(String(format: "Fester Standort  %.5f, %.5f", c.latitude, c.longitude))
                        .font(.footnote.monospacedDigit())
                }
                stopButton
            }
        }
    }

    private var fixedCoordinate: Coordinate? {
        if case .fixed(let c) = engine.activity { return c }
        return nil
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 10, height: 10)
            Text(engine.connection.title).font(.subheadline.bold())
            Spacer()
            if engine.connection == .connected {
                Label(engine.isConfirmed ? "iPhone bestätigt" : "warte auf iOS…",
                      systemImage: engine.isConfirmed ? "checkmark.seal.fill" : "hourglass")
                    .font(.caption)
                    .foregroundStyle(engine.isConfirmed ? Color.green : Color.secondary)
            }
        }
    }

    private var statusColor: Color {
        switch engine.connection {
        case .connected: return .green
        case .connecting: return .yellow
        case .reconnecting: return .red
        case .idle: return .gray
        }
    }

    private func routeInfo(sample: MotionSample, plan: RoutePlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Int(sample.speedKmh.rounded()))")
                    .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                Text("km/h").font(.headline)
                Spacer()
                VStack(alignment: .trailing) {
                    Text(phaseText(sample)).font(.subheadline.bold()).foregroundStyle(phaseColor(sample.phase))
                    Text(String(format: "noch %.1f km", sample.distanceRemaining / 1000)).font(.caption)
                }
            }
            if let next = sample.nextStop {
                Label("Nächster Halt: \(next.name) · \(String(format: "%.1f km", max(0, next.distance - sample.distanceTravelled) / 1000))",
                      systemImage: "tram")
                    .font(.caption)
            } else if let end = plan.endName {
                Label("Ziel: \(end)", systemImage: "flag.checkered").font(.caption)
            }
            Text(plan.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func phaseText(_ s: MotionSample) -> String {
        switch s.phase {
        case .accelerating: return "Beschleunigt"
        case .cruising: return "Fährt"
        case .braking: return "Bremst"
        case .dwelling: return "Hält · \(Int(s.dwellRemaining.rounded())) s"
        case .stoppedByUser: return "Angehalten"
        case .finished: return "Am Ziel"
        }
    }

    private func phaseColor(_ p: MotionPhase) -> Color {
        switch p {
        case .braking, .stoppedByUser: return .orange
        case .dwelling: return .purple
        case .finished: return .green
        default: return .primary
        }
    }

    private func liveSpeed(mode: TravelMode) -> some View {
        let binding = Binding<Double>(
            get: { model.settings.speed(for: mode) },
            set: {
                model.settings.setSpeed($0.rounded(), for: mode)
                engine.setCruise($0.rounded())
            }
        )
        return HStack {
            Image(systemName: "tortoise")
            Slider(value: binding, in: mode.speedRangeKmh, step: 1)
            Image(systemName: "hare")
            Text("\(Int(binding.wrappedValue))").font(.caption.monospacedDigit()).frame(width: 34)
        }
    }

    private var stopButton: some View {
        Button(role: .destructive) {
            stopping = true
            Task {
                await engine.stop()
                stopping = false
            }
        } label: {
            if stopping { ProgressView().frame(maxWidth: .infinity) }
            else { Label("Stopp", systemImage: "stop.fill").frame(maxWidth: .infinity) }
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .disabled(stopping)
    }
}

/// Search for places and stations with Apple Maps autocomplete.
struct PlaceSearchSheet: View {
    let near: Coordinate?
    let onPick: (Place) -> Void
    @StateObject private var search = PlaceSearch()
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List(search.results, id: \.self) { item in
                Button {
                    Task {
                        if let place = await search.resolve(item) {
                            onPick(place)
                            dismiss()
                        }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.title)
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if search.results.isEmpty {
                    ContentUnavailableView("Ort suchen", systemImage: "magnifyingglass",
                                           description: Text("Zum Beispiel „Hamburg Hbf“ oder eine Adresse."))
                }
            }
            .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ort, Adresse, Bahnhof")
            .navigationTitle("Suchen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
            .onAppear { search.setRegion(around: near) }
        }
    }
}
