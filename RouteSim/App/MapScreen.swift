import MapKit
import RouteSimCore
import SwiftUI
import UniformTypeIdentifiers

struct MapScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @StateObject private var planner = PlannerModel()
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showSearch = false
    @State private var showGPXImport = false
    @State private var followVehicle = true
    @State private var panelExpanded = true
    @State private var panelHeight: CGFloat = 0
    @Namespace private var modeSelection

    var body: some View {
        ZStack(alignment: .top) {
            map
            VStack(spacing: 10) {
                topBar
                if planner.picking != .none { pickBanner }
                Spacer(minLength: 0)
                bottomPanel
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .animation(.smooth(duration: 0.3), value: planner.picking)
        }
        .onChange(of: planner.mode) { _, _ in planner.reset() }
        .sheet(isPresented: $showSearch) {
            PlaceSearchSheet(near: engine.simulated ?? planner.start?.coordinate) { place in
                Task { await planner.place(place.coordinate, named: place.name) }
                camera = .region(MKCoordinateRegion(center: place.coordinate.cl, latitudinalMeters: 3000, longitudinalMeters: 3000))
            }
        }
        .fileImporter(isPresented: $showGPXImport, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { result in
            if case .success(let url) = result {
                planner.importGPX(url, mode: planner.mode.travel ?? .walking)
                if let p = planner.preview { focus(on: p) }
            }
        }
        .onChange(of: engine.simulated) { _, new in
            guard followVehicle, engine.isRunning, let c = new else { return }
            withAnimation(.linear(duration: 0.8)) {
                camera = .camera(MapCamera(centerCoordinate: c.cl, distance: cameraDistance))
            }
        }
    }

    private var cameraDistance: Double {
        switch engine.plan?.mode {
        case .train: return 6000
        case .driving: return 2500
        case .cycling: return 1500
        default: return 900
        }
    }

    // MARK: Map

    private var displayedPlan: RoutePlan? { engine.plan ?? planner.preview }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let plan = displayedPlan {
                    MapPolyline(coordinates: plan.path.points.map(\.cl))
                        .stroke(plan.mode.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    ForEach(plan.stops) { stop in
                        Annotation(stop.name, coordinate: stop.coordinate.cl) {
                            Image(systemName: "tram.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white, plan.mode.tint)
                        }
                    }
                }
                ForEach(planner.waypoints) { w in
                    Marker(w.name, systemImage: "smallcircle.filled.circle", coordinate: w.coordinate.cl).tint(.gray)
                }
                if !engine.isRunning {
                    if planner.mode == .fixed, let f = planner.fixedPlace {
                        Marker(f.name, systemImage: "mappin", coordinate: f.coordinate.cl).tint(.red)
                    } else {
                        if let s = planner.start { Marker(s.name, systemImage: "flag", coordinate: s.coordinate.cl).tint(.green) }
                        if let d = planner.destination { Marker(d.name, systemImage: "flag.checkered", coordinate: d.coordinate.cl).tint(.red) }
                    }
                }
                if let c = engine.simulated {
                    Annotation("Simuliert", coordinate: c.cl) {
                        VehicleMarker(mode: engine.plan?.mode, course: engine.sample?.course ?? 0,
                                      confirmed: engine.isConfirmed)
                    }
                }
            }
            .mapStyle(.standard(pointsOfInterest: .including([.publicTransport])))
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            // Keeps the camera centre, compass and legal text clear of the floating panels.
            .safeAreaPadding(.top, 62)
            .safeAreaPadding(.bottom, panelHeight + 10)
            .onTapGesture { point in
                guard planner.picking != .none || (!engine.isRunning && planner.mode == .fixed),
                      let c = proxy.convert(point, from: .local) else { return }
                if planner.mode == .fixed && planner.picking == .none { planner.picking = .fixed }
                Task { await planner.place(Coordinate(c)) }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { _ in followVehicle = false })
            .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: Top

    private var topBar: some View {
        GlassGroup {
            HStack(spacing: 10) {
                Button { showSearch = true } label: {
                    Label("Ort oder Bahnhof suchen", systemImage: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .frame(height: 50)
                        .contentShape(Capsule())
                        .glass(in: Capsule(), interactive: true)
                }
                Button {
                    followVehicle = true
                    if let c = engine.simulated {
                        camera = .camera(MapCamera(centerCoordinate: c.cl, distance: cameraDistance))
                    } else {
                        camera = .userLocation(fallback: .automatic)
                    }
                } label: {
                    Image(systemName: followVehicle ? "location.fill" : "location")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                        .glass(in: Circle(), interactive: true)
                }
                .accessibilityLabel("Auf Standort zentrieren")
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private var pickBanner: some View {
        HStack {
            Image(systemName: "hand.tap.fill").foregroundStyle(Theme.accent)
            Text(pickText).font(.subheadline.weight(.medium))
            Spacer()
            Button(planner.picking == .waypoint ? "Fertig" : "Abbrechen") { planner.picking = .none }
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glass(in: Capsule())
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var pickText: String {
        switch planner.picking {
        case .fixed: return "Tippe auf die Karte für den Standort"
        case .start: return "Tippe auf die Karte für den Start"
        case .destination: return "Tippe auf die Karte für das Ziel"
        case .waypoint: return "Tippe Zwischenpunkte auf die Karte"
        case .none: return ""
        }
    }

    // MARK: Bottom

    private var bottomPanel: some View {
        GlassGroup {
            VStack(spacing: 10) {
                if engine.isRunning {
                    LiveHUD(message: planner.message)
                } else {
                    modeBar
                    VStack(spacing: 12) {
                        Button {
                            withAnimation(.smooth) { panelExpanded.toggle() }
                        } label: {
                            Capsule().fill(.secondary.opacity(0.5)).frame(width: 40, height: 5)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(panelExpanded ? "Planung einklappen" : "Planung ausklappen")
                        if panelExpanded {
                            if planner.mode == .fixed { fixedSection } else { routeSection }
                            if let msg = planner.message {
                                Text(msg).font(.footnote).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, panelExpanded ? 16 : 10)
                    .glassCard()
                }
            }
        }
    }

    /// Fixed place or a way to travel; the selected one shows its name.
    private var modeBar: some View {
        HStack(spacing: 2) {
            ForEach(PlanMode.allCases) { m in
                let selected = planner.mode == m
                Button {
                    withAnimation(.snappy) {
                        planner.mode = m
                        panelExpanded = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: m.systemImage)
                        if selected { Text(m.title).lineLimit(1).fixedSize() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: selected ? nil : .infinity)
                    .frame(height: 42)
                    .background {
                        if selected {
                            Capsule().fill(Theme.gradient(m.tint))
                                .matchedGeometryEffect(id: "mode", in: modeSelection)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(m.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(5)
        .glass(in: Capsule())
    }

    private var fixedSection: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(systemImage: "mappin", color: PlanMode.fixed.tint, size: 36)
                Text(planner.fixedPlace?.name ?? "Tippe auf die Karte oder suche einen Ort")
                    .lineLimit(2).font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            Button {
                if let p = planner.fixedPlace { engine.startFixed(p.coordinate) }
            } label: {
                Label("Standort setzen", systemImage: "location.fill").frame(maxWidth: .infinity)
            }
            .solidButton(tint: PlanMode.fixed.tint)
            .disabled(planner.fixedPlace == nil || !model.hasPairing)
            if !model.hasPairing { pairingHint }
        }
    }

    private var pairingHint: some View {
        Label("Zuerst im Tab „Verbindung“ dieses iPhone koppeln.", systemImage: "exclamationmark.circle.fill")
            .font(.footnote).foregroundStyle(.orange)
    }

    private var routeSection: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                placeRow(icon: "flag.fill", color: .green, place: planner.start, placeholder: "Start wählen", target: .start)
                Divider().padding(.leading, 54)
                placeRow(icon: "flag.checkered", color: .red, place: planner.destination, placeholder: "Ziel wählen", target: .destination)
            }
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if planner.mode != .train {
                HStack {
                    Toggle("Straßen folgen", isOn: $planner.followStreets).font(.subheadline)
                    Button {
                        planner.picking = .waypoint
                    } label: { Label("Zwischenpunkt", systemImage: "plus") }
                        .font(.subheadline)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
                if !planner.waypoints.isEmpty {
                    HStack {
                        Text("\(planner.waypoints.count) Zwischenpunkte").font(.footnote)
                        Spacer()
                        Button("Entfernen") { planner.waypoints = []; planner.preview = nil }.font(.footnote)
                    }
                }
            }

            speedSlider

            if planner.mode == .train && planner.trainOptions.count > 1 {
                trainPicker
            }

            HStack {
                Button {
                    Task {
                        await planner.compute(settings: model.settings)
                        if let p = planner.preview { focus(on: p) }
                    }
                } label: {
                    if planner.busy { ProgressView().frame(maxWidth: .infinity) }
                    else { Label(planner.mode == .train ? "Züge suchen" : "Route berechnen", systemImage: "point.topleft.down.to.point.bottomright.curvepath").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(planner.mode.tint)
                .disabled(planner.busy || planner.start == nil || planner.destination == nil)

                Menu {
                    Button { showGPXImport = true } label: { Label("GPX importieren", systemImage: "square.and.arrow.down") }
                    Button { planner.swap() } label: { Label("Start/Ziel tauschen", systemImage: "arrow.up.arrow.down") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 46, height: 46)
                        .background(.primary.opacity(0.08), in: Circle())
                }
                .accessibilityLabel("Weitere Aktionen")
            }

            if let plan = planner.preview {
                PlanSummary(plan: plan, profile: model.settings.profile(for: plan.mode))
                Button {
                    engine.startRoute(plan, cruiseKmh: model.settings.speed(for: plan.mode))
                    followVehicle = true
                } label: {
                    Label("Losfahren", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .solidButton(tint: plan.mode.tint)
                .disabled(!model.hasPairing)
                if !model.hasPairing { pairingHint }
            }
        }
    }

    private func placeRow(icon: String, color: Color, place: Place?, placeholder: String, target: PickTarget) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: icon, color: color, size: 28)
            Text(place?.name ?? placeholder)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(place == nil ? Color.secondary : Color.primary)
                .lineLimit(1)
            Spacer()
            Button { planner.picking = target } label: { Image(systemName: "hand.tap") }
                .accessibilityLabel("Auf der Karte wählen")
            Button {
                planner.picking = target
                showSearch = true
            } label: { Image(systemName: "magnifyingglass") }
                .accessibilityLabel("Suchen")
            if target == .start, let c = engine.simulated ?? engine.reported.map({ Coordinate($0.coordinate) }) {
                Button {
                    planner.start = Place(name: "Aktueller Ort", coordinate: c)
                    planner.preview = nil
                } label: { Image(systemName: "location") }
                    .accessibilityLabel("Aktuellen Ort nehmen")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private var speedSlider: some View {
        let mode = planner.mode.travel ?? .walking
        let binding = Binding<Double>(
            get: { model.settings.speed(for: mode) },
            set: { model.settings.setSpeed($0.rounded(), for: mode) }
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Geschwindigkeit").font(.subheadline)
                Spacer()
                Text("\(Int(binding.wrappedValue)) km/h")
                    .font(.system(.headline, design: .rounded).monospacedDigit())
                    .foregroundStyle(mode.tint)
            }
            Slider(value: binding, in: mode.speedRangeKmh, step: 1).tint(mode.tint)
        }
    }

    private var trainPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Zuglinie").font(.subheadline.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(planner.trainOptions) { c in
                        Button {
                            planner.preview = c.plan
                            focus(on: c.plan)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(c.title).font(.subheadline.bold())
                                Text(c.subtitle).font(.caption2).lineLimit(2)
                            }
                            .frame(width: 190, alignment: .leading)
                            .padding(12)
                            .background(planner.preview == c.plan ? Color.purple.opacity(0.25) : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func focus(on plan: RoutePlan) {
        let pts = plan.path.points
        guard let first = pts.first else { return }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for p in pts {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max(0.005, (maxLat - minLat) * 1.5), longitudeDelta: max(0.005, (maxLon - minLon) * 1.5))
        followVehicle = false
        withAnimation { camera = .region(MKCoordinateRegion(center: center, span: span)) }
    }
}

struct VehicleMarker: View {
    let mode: TravelMode?
    let course: Double
    let confirmed: Bool

    var body: some View {
        let color = confirmed ? (mode?.tint ?? Theme.accent) : .orange
        ZStack {
            Circle().fill(color.opacity(0.22)).frame(width: 60, height: 60)
            Circle().fill(Theme.gradient(color)).frame(width: 36, height: 36)
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            Image(systemName: mode == nil ? "location.fill" : "location.north.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(mode == nil ? 0 : course))
        }
    }
}

struct PlanSummary: View {
    let plan: RoutePlan
    let profile: MotionProfile
    @State private var duration: Double?

    var body: some View {
        HStack(spacing: 14) {
            Label(String(format: "%.1f km", locale: .current, plan.length / 1000), systemImage: "ruler")
            if plan.mode == .train { Label(plan.stops.count == 1 ? "1 Halt" : "\(plan.stops.count) Halte", systemImage: "tram") }
            if let d = duration { Label(formatDuration(d), systemImage: "clock") }
            Spacer()
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .task(id: "\(plan.name)\(plan.length)\(profile.cruiseKmh)") {
            let p = plan, prof = profile
            let d = await Task.detached(priority: .utility) {
                MotionSimulator.simulate(plan: p, profile: prof, dt: 2).last?.t
            }.value
            duration = d
        }
    }
}

func formatDuration(_ s: Double) -> String {
    let total = Int(s.rounded())
    let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
    if h > 0 { return "\(h) h \(m) min" }
    if m > 0 { return "\(m) min \(sec) s" }
    return "\(sec) s"
}
