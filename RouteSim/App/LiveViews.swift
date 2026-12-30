import MapKit
import RouteSimCore
import SwiftUI

/// Shown on the map while a simulation runs.
struct LiveHUD: View {
    let message: String?
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @State private var stopping = false

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 12) {
                statusRow
                if let sample = engine.sample, let plan = engine.plan {
                    routeInfo(sample: sample, plan: plan)
                    RouteProgress(plan: plan, sample: sample)
                    liveSpeed(mode: plan.mode)
                } else if let c = fixedCoordinate {
                    HStack(spacing: 12) {
                        IconBadge(systemImage: "mappin", color: PlanMode.fixed.tint, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Fester Standort").font(.headline)
                            Text(String(format: "%.5f, %.5f", c.latitude, c.longitude))
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .glassCard()

            HStack(spacing: 10) {
                if engine.plan != nil {
                    Button {
                        engine.braking.toggle()
                    } label: {
                        Label(engine.braking ? "Weiterfahren" : "Anhalten",
                              systemImage: engine.braking ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(tint: engine.braking ? .green : .orange)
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
            Circle().fill(statusColor).frame(width: 9, height: 9)
                .shadow(color: statusColor, radius: 4)
            Text(engine.connection.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Spacer(minLength: 4)
            if engine.connection == .connected {
                Chip(text: engine.isConfirmed ? "Bestätigt" : "Warte auf iOS",
                     systemImage: engine.isConfirmed ? "checkmark.seal.fill" : "hourglass",
                     color: engine.isConfirmed ? .green : .secondary)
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
        HStack(spacing: 18) {
            SpeedGauge(kmh: sample.speedKmh,
                       maximum: max(model.settings.speed(for: plan.mode) * 1.1, 10),
                       color: plan.mode.tint)
            VStack(alignment: .leading, spacing: 7) {
                Chip(text: phaseText(sample), systemImage: phaseIcon(sample.phase), color: phaseColor(sample.phase))
                if let next = sample.nextStop {
                    info("Nächster Halt", "\(next.name) · \(kilometres(next.distance - sample.distanceTravelled))")
                } else {
                    info("Ziel", plan.endName ?? plan.name)
                }
                info("Noch", kilometres(sample.distanceRemaining))
                appsSee
            }
            Spacer(minLength: 0)
        }
    }

    /// What iOS really hands to other apps, not what we asked for.
    @ViewBuilder
    private var appsSee: some View {
        if let kmh = engine.reportedSpeedKmh {
            Label("Apps sehen \(Int(kmh.rounded())) km/h", systemImage: "gauge.with.needle")
                .font(.caption.weight(.semibold)).foregroundStyle(.green)
        } else {
            Label("Apps sehen kein Tempo", systemImage: "gauge.with.needle")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    private func info(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func kilometres(_ metres: Double) -> String {
        String(format: "%.1f km", locale: .current, max(0, metres) / 1000)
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

    private func phaseIcon(_ p: MotionPhase) -> String {
        switch p {
        case .accelerating: return "arrow.up.right"
        case .cruising: return "arrow.right"
        case .braking: return "arrow.down.right"
        case .dwelling, .stoppedByUser: return "pause.fill"
        case .finished: return "flag.checkered"
        }
    }

    private func phaseColor(_ p: MotionPhase) -> Color {
        switch p {
        case .braking, .stoppedByUser: return .orange
        case .dwelling: return .purple
        case .finished, .accelerating: return .green
        case .cruising: return Theme.accent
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
        return HStack(spacing: 10) {
            Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
            Slider(value: binding, in: mode.speedRangeKmh, step: 1).tint(mode.tint)
            Image(systemName: "hare.fill").foregroundStyle(.secondary)
            Text("\(Int(binding.wrappedValue))")
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .frame(width: 36, alignment: .trailing)
        }
        .font(.caption)
        .accessibilityLabel("Reisegeschwindigkeit")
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
        .glassButton(tint: .red)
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
                    HStack(spacing: 12) {
                        IconBadge(systemImage: "mappin", color: Theme.accent)
                        VStack(alignment: .leading) {
                            Text(item.title).foregroundStyle(Color.primary)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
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
        .presentationDetents([.medium, .large])
    }
}
