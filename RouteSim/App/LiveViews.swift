import MapKit
import RouteSimCore
import SwiftUI

/// Shown on the map while a simulation runs.
struct LiveHUD: View {
    /// Plan the next drive from here while the location stays as it is.
    let onContinue: () -> Void
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @EnvironmentObject var vpn: LocalDevVPN
    @State private var stopping = false

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 12) {
                statusRow
                if let sample = engine.sample, let plan = engine.plan {
                    routeInfo(sample: sample, plan: plan)
                    RouteProgress(plan: plan, sample: sample)
                    if sample.phase == .finished {
                        EmptyView()
                    } else if sample.plannedArrival == nil && sample.plannedDeparture == nil {
                        liveSpeed(plan: plan)
                    } else if sample.plannedDeparture != nil && sample.distanceTravelled == 0 {
                        Button("Sofort abfahren", systemImage: "forward.fill") { engine.departNow() }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(plan.mode.tint)
                            .font(.subheadline.weight(.semibold))
                    }
                    if sample.phase == .stoppedByUser, engine.next == nil {
                        Button("Andere Fahrt ab hier", systemImage: "arrow.triangle.turn.up.right.diamond") { onContinue() }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                            .font(.subheadline.weight(.semibold))
                    }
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
                if let setup = engine.setup {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(setup).font(.footnote)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                } else if engine.connection != .connected && !vpn.isOn && LocalDevVPN.isResponsible(for: model.settings.deviceIP) {
                    Button("LocalDevVPN einschalten", systemImage: "network.badge.shield.half.filled") { model.turnOnVPN(force: true) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .font(.subheadline.weight(.semibold))
                }
            }
            .animation(.smooth, value: engine.setup)
            .animation(.smooth, value: engine.connection)
            .padding(16)
            .glassCard()

            HStack(spacing: 10) {
                if engine.canContinueFromHere {
                    Button(action: onContinue) {
                        Label("Von hier losfahren", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(tint: Theme.accent)
                } else if engine.plan != nil {
                    Button {
                        engine.braking.toggle()
                    } label: {
                        Label(engine.braking ? "Weiterfahren" : "Anhalten",
                              systemImage: engine.braking ? "play.fill" : "pause.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(tint: engine.braking ? .green : .orange)
                }
                stopButton(wide: !engine.canContinueFromHere)
            }
        }
        .task { await watchVPN() }
    }

    /// Keeps "LocalDevVPN einschalten" up to date while there is no connection.
    private func watchVPN() async {
        while !Task.isCancelled {
            if engine.connection != .connected { vpn.refresh(ip: model.settings.deviceIP) }
            try? await Task.sleep(for: .seconds(1))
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
            if engine.connection == .connected, let t = engine.arrival, engine.sample?.phase != .finished {
                HStack(spacing: 4) {
                    Text("Ankunft").foregroundStyle(.secondary)
                    Text(t, style: .time).fontWeight(.bold)
                }
                .font(.subheadline.monospacedDigit())
            } else if engine.connection == .connected {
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
            SpeedGauge(kmh: sample.speedKmh, maximum: gaugeMaximum(plan), color: plan.mode.tint)
                .overlay(alignment: .bottomTrailing) {
                    if let limit = sample.speedLimit {
                        LimitSign(kmh: limit).offset(x: 4, y: -2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.bouncy, value: sample.speedLimit)
            VStack(alignment: .leading, spacing: 7) {
                Chip(text: phaseText(sample), systemImage: phaseIcon(sample.phase), color: phaseColor(sample.phase))
                if let next = engine.nextStation {
                    info("Nächster Halt · " + (engine.nextArrival.map { "\(clockTime($0)) · " } ?? "")
                            + kilometres(next.distance - sample.distanceTravelled), next.name)
                } else {
                    info(engine.next == nil ? "Ziel" : "Danach", engine.next?.name ?? engine.destinationName ?? plan.name)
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

    private func gaugeMaximum(_ plan: RoutePlan) -> Double {
        if engine.sample?.plannedArrival != nil { return max(160, (engine.sample?.speedKmh ?? 0) * 1.1) }
        // In town the needle should not stay at the very left just because 130 is allowed elsewhere.
        if let limit = engine.sample?.speedLimit {
            return max(60, min(limit, model.settings.speed(for: plan)) * 1.25)
        }
        return max(model.settings.speed(for: plan) * 1.1, 10)
    }

    private func phaseText(_ s: MotionSample) -> String {
        switch s.phase {
        case .accelerating: return "Beschleunigt"
        case .cruising: return "Fährt"
        case .braking: return "Bremst"
        case .dwelling:
            if let t = s.plannedDeparture { return "Abfahrt \(clockTime(t))" }
            return "\(engine.isAtSignal ? "Rote Ampel" : "Hält") · \(Int(s.dwellRemaining.rounded())) s"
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

    private func liveSpeed(plan: RoutePlan) -> some View {
        let mode = plan.mode, limited = plan.speedZones != nil
        let binding = Binding<Double>(
            get: { model.settings.speed(for: mode, limited: limited) },
            set: {
                model.settings.setSpeed($0.rounded(), for: mode, limited: limited)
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
        .accessibilityLabel(limited ? "Höchsttempo" : "Reisegeschwindigkeit")
    }

    private func stopButton(wide: Bool) -> some View {
        Button(role: .destructive) {
            stopping = true
            Task {
                await engine.stop()
                stopping = false
            }
        } label: {
            if stopping { ProgressView().frame(maxWidth: wide ? .infinity : nil) }
            else { Label("Stopp", systemImage: "stop.fill").fixedSize().frame(maxWidth: wide ? .infinity : nil) }
        }
        .glassButton(tint: .red)
        .disabled(stopping)
    }
}

/// Search for places and stations with Apple Maps autocomplete.
struct PlaceSearchSheet: View {
    let title: String
    let near: Coordinate?
    /// The simulated location, if one is active.
    let here: Coordinate?
    let saved: [SavedPlace]
    let onPick: (Place) -> Void
    let onMap: () -> Void
    @StateObject private var search = PlaceSearch()
    @Environment(\.dismiss) private var dismiss
    @State private var locating = false
    @State private var note: String?
    @State private var failed: MKLocalSearchCompletion?
    @State private var location = CurrentLocation()
    /// Closing the sheet ends it, a late answer must not change the plan any more.
    @State private var looking: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if search.query.isEmpty { suggestions } else { results }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if !search.query.isEmpty && search.results.isEmpty {
                    if search.isSearching {
                        ProgressView()
                    } else if search.failed {
                        ContentUnavailableView("Suche gerade nicht möglich", systemImage: "wifi.slash",
                                               description: Text("Prüfe deine Internetverbindung."))
                    } else {
                        ContentUnavailableView.search(text: search.query)
                    }
                }
            }
            .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ort, Adresse, Bahnhof")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
            .onAppear { search.setRegion(around: near) }
            .onDisappear { looking?.cancel() }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var suggestions: some View {
        Section {
            row("Aktueller Ort", note, icon: "location.fill", color: Theme.accent) {
                if let here { return pick(Place(name: "Aktueller Ort", coordinate: here)) }
                locating = true
                note = nil
                looking = Task {
                    let found = await location.get()
                    guard !Task.isCancelled else { return }
                    if let c = found {
                        pick(Place(name: "Aktueller Ort", coordinate: c))
                    } else {
                        note = "Standort gerade nicht verfügbar"
                    }
                    locating = false
                }
            }
            .disabled(locating)
            row("Auf der Karte wählen", nil, icon: "hand.tap.fill", color: .green) {
                onMap()
                dismiss()
            }
        }
        if !saved.isEmpty {
            Section("Zuletzt") {
                ForEach(saved, id: \.coordinate) { p in
                    row(p.name, nil, icon: "clock.arrow.circlepath", color: .gray) { pick(Place(p)) }
                }
            }
        }
    }

    private var results: some View {
        ForEach(search.results, id: \.self) { item in
            let subtitle = item == failed ? "Konnte nicht geladen werden, bitte noch einmal tippen" : item.subtitle
            row(item.title, subtitle.isEmpty ? nil : subtitle, icon: "mappin", color: PlanMode.fixed.tint) {
                locating = true
                failed = nil
                looking = Task {
                    let found = await search.resolve(item)
                    guard !Task.isCancelled else { return }
                    if let found { pick(found) } else { failed = item }
                    locating = false
                }
            }
            .disabled(locating)
        }
    }

    private func pick(_ place: Place) {
        onPick(place)
        dismiss()
    }

    private func row(_ title: String, _ subtitle: String?, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconBadge(systemImage: icon, color: color, size: 32)
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(Color.primary)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .listRowBackground(Color.clear)
    }
}
