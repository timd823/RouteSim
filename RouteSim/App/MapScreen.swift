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

    var body: some View {
        ZStack(alignment: .top) {
            map
            VStack(spacing: 8) {
                topBar
                if planner.picking != .none { pickBanner }
                Spacer()
                bottomPanel
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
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
                        .stroke(plan.mode == .train ? Color.purple : Color.blue, lineWidth: 5)
                    ForEach(plan.stops) { stop in
                        Annotation(stop.name, coordinate: stop.coordinate.cl) {
                            Image(systemName: "tram.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white, .purple)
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
        HStack(spacing: 8) {
            Button { showSearch = true } label: {
                Label("Ort oder Bahnhof suchen", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            Button {
                followVehicle = true
                if let c = engine.simulated {
                    camera = .camera(MapCamera(centerCoordinate: c.cl, distance: cameraDistance))
                } else {
                    camera = .userLocation(fallback: .automatic)
                }
            } label: {
                Image(systemName: followVehicle ? "location.fill" : "location")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(.top, 4)
    }

    private var pickBanner: some View {
        HStack {
            Image(systemName: "hand.tap")
            Text(pickText).font(.subheadline)
            Spacer()
            Button(planner.picking == .waypoint ? "Fertig" : "Abbrechen") { planner.picking = .none }
        }
        .padding(10)
        .background(.yellow.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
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
        VStack(spacing: 10) {
            if engine.isRunning {
                LiveHUD()
            } else {
                Button {
                    withAnimation { panelExpanded.toggle() }
                } label: {
                    Capsule().fill(.secondary).frame(width: 40, height: 5)
                }
                .buttonStyle(.plain)
                if panelExpanded { plannerPanel }
            }
            if let msg = planner.message {
                Text(msg).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var plannerPanel: some View {
        VStack(spacing: 12) {
            Picker("Modus", selection: $planner.mode) {
                ForEach(PlanMode.allCases) { m in
                    Label(m.title, systemImage: m.systemImage).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: planner.mode) { _, _ in planner.reset() }

            if planner.mode == .fixed {
                fixedSection
            } else {
                routeSection
            }
        }
    }

    private var fixedSection: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "mappin").foregroundStyle(.red)
                Text(planner.fixedPlace?.name ?? "Tippe auf die Karte oder suche einen Ort")
                    .lineLimit(2).font(.subheadline)
                Spacer()
            }
            Button {
                if let p = planner.fixedPlace { engine.startFixed(p.coordinate) }
            } label: {
                Label("Standort setzen", systemImage: "location.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(planner.fixedPlace == nil || !model.hasPairing)
            if !model.hasPairing { pairingHint }
        }
    }

    private var pairingHint: some View {
        Text("Zuerst im Tab „Verbindung“ die Pairing-Datei importieren.")
            .font(.footnote).foregroundStyle(.orange)
    }

    private var routeSection: some View {
        VStack(spacing: 10) {
            placeRow(icon: "flag", color: .green, place: planner.start, placeholder: "Start wählen", target: .start)
            placeRow(icon: "flag.checkered", color: .red, place: planner.destination, placeholder: "Ziel wählen", target: .destination)

            if planner.mode != .train {
                HStack {
                    Toggle("Straßen folgen", isOn: $planner.followStreets).font(.subheadline)
                    Button {
                        planner.picking = .waypoint
                    } label: { Label("Zwischenpunkt", systemImage: "plus.circle") }
                        .font(.subheadline)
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
                .disabled(planner.busy || planner.start == nil || planner.destination == nil)

                Menu {
                    Button { showGPXImport = true } label: { Label("GPX importieren", systemImage: "square.and.arrow.down") }
                    Button { planner.swap() } label: { Label("Start/Ziel tauschen", systemImage: "arrow.up.arrow.down") }
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
            }

            if let plan = planner.preview {
                PlanSummary(plan: plan, profile: model.settings.profile(for: plan.mode))
                Button {
                    engine.startRoute(plan, cruiseKmh: model.settings.speed(for: plan.mode))
                    followVehicle = true
                } label: {
                    Label("Losfahren", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.hasPairing)
                if !model.hasPairing { pairingHint }
            }
        }
    }

    private func placeRow(icon: String, color: Color, place: Place?, placeholder: String, target: PickTarget) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(color).frame(width: 22)
            Text(place?.name ?? placeholder)
                .font(.subheadline)
                .foregroundStyle(place == nil ? Color.secondary : Color.primary)
                .lineLimit(1)
            Spacer()
            Button { planner.picking = target } label: { Image(systemName: "hand.tap") }
            Button {
                planner.picking = target
                showSearch = true
            } label: { Image(systemName: "magnifyingglass") }
            if target == .start, let c = engine.simulated ?? engine.reported.map({ Coordinate($0.coordinate) }) {
                Button {
                    planner.start = Place(name: "Aktueller Ort", coordinate: c)
                    planner.preview = nil
                } label: { Image(systemName: "location") }
            }
        }
        .buttonStyle(.borderless)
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
                Text("\(Int(binding.wrappedValue)) km/h").font(.subheadline.monospacedDigit().bold())
            }
            Slider(value: binding, in: mode.speedRangeKmh, step: 1)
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
                            .padding(8)
                            .background(planner.preview == c.plan ? Color.purple.opacity(0.25) : Color.secondary.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10))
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
        ZStack {
            Circle().fill(confirmed ? Color.blue : Color.orange).frame(width: 34, height: 34)
                .shadow(radius: 3)
            Image(systemName: mode == nil ? "location.fill" : "location.north.fill")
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
            Label(String(format: "%.1f km", plan.length / 1000), systemImage: "ruler")
            if plan.mode == .train { Label("\(plan.stops.count) Halte", systemImage: "tram") }
            if let d = duration { Label(formatDuration(d), systemImage: "clock") }
            Spacer()
        }
        .font(.footnote)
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
