import MapKit
import RouteSimCore
import SwiftUI
import UniformTypeIdentifiers

struct MapScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: LocationEngine
    @EnvironmentObject var trips: TripStore
    @StateObject private var planner = PlannerModel()
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showSearch = false
    @State private var showTrips = false
    @State private var showGPXImport = false
    @State private var followVehicle = true
    @State private var panelExpanded = true
    @State private var panelHeight: CGFloat = 0
    @State private var launch: Launch?
    /// Planning the next drive while the current location stays active.
    @State private var planning = false
    @Namespace private var modeSelection

    private var showsPlanner: Bool { !engine.isRunning || planning }

    private struct Launch: Identifiable {
        let id = UUID()
        let mode: PlanMode
        let destination: String
    }

    var body: some View {
        ZStack(alignment: .top) {
            if mapLoaded { map } else { Color(.systemBackground).ignoresSafeArea() }
            statusBarFade
            VStack(spacing: 10) {
                topBar
                notices
                if planner.picking != .none && !showSearch { pickBanner }
                Spacer(minLength: 0)
                bottomPanel
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .animation(.smooth(duration: 0.3), value: planner.picking)
            .animation(.smooth(duration: 0.3), value: showSearch)
            .animation(.smooth(duration: 0.3), value: engine.mobileStep)
            .animation(.smooth(duration: 0.3), value: engine.clearProblem)
            if let launch {
                LaunchAnimation(mode: launch.mode, destination: launch.destination) { self.launch = nil }
                    .id(launch.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(.smooth(duration: 0.4), value: showsPlanner)
        .onChange(of: engine.isRunning) { _, running in if !running { planning = false } }
        .onChange(of: planner.request) { _, new in
            if new.ready { compute() }
        }
        .sheet(isPresented: $showSearch, onDismiss: { if planner.picking != .none && !pickingOnMap { planner.picking = .none } }) {
            PlaceSearchSheet(title: searchTitle, near: engine.simulated ?? planner.start?.coordinate, here: engine.simulated, saved: trips.places) { place in
                planner.set(place, as: planner.picking)
                camera = .region(MKCoordinateRegion(center: place.coordinate.cl, latitudinalMeters: 3000, longitudinalMeters: 3000))
            } onMap: {
                if planner.picking == .none { planner.picking = nextTarget }
                pickingOnMap = true
            }
        }
        .sheet(isPresented: $showTrips) {
            TripsSheet { trip in
                planner.load(trip, settings: model.settings) { model.roadsLoaded($0) }
                panelExpanded = true
                show(trip)
            } onStart: { trip in
                planner.load(trip, settings: model.settings) { model.roadsLoaded($0) }
                show(trip)
                var trip = trip
                // Its train has left already: the same journey from the first station, starting now.
                if let plan = trip.plan, let t = plan.timetable, t.departure < Date() { trip.plan = plan.departing(at: Date()) }
                start(trip)
            }
        }
        .fileImporter(isPresented: $showGPXImport, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { result in
            if case .success(let url) = result {
                planner.importGPX(url)
                if let p = planner.preview { focus(on: p) }
            }
        }
        .onChange(of: planner.picking) { _, new in if new == .none { pickingOnMap = false } }
        .onChange(of: displayedPlan?.path, initial: true) { _, path in
            line = path?.simplified(tolerance: 2).map(\.cl) ?? []
        }
        .onChange(of: phase) { _, new in
            if new == .active && showsPlanner { planner.dropDepartedTrain(settings: model.settings) }
            if new == .active { mapLoaded = true }
        }
        .task(id: phase) {
            // Nobody sees the map in the background. Without it the app needs far less memory
            // and iOS has less reason to end it.
            guard phase == .background, engine.isRunning else { return }
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { mapLoaded = false }
        }
        .sensoryFeedback(.success, trigger: engine.mobileStep) { _, new in new == .switchOn }
        .onChange(of: engine.simulated) { _, new in
            guard followVehicle, engine.isRunning, !planning, phase == .active, let c = new else { return }
            withAnimation(.linear(duration: 0.8)) { camera = driveCamera(at: c) }
        }
        .sensoryFeedback(.success, trigger: engine.sample?.phase == .finished) { _, new in new }
        .sensoryFeedback(.selection, trigger: planner.mode)
    }

    /// The target is chosen by a tap on the map, not in the search sheet.
    @State private var pickingOnMap = false
    /// The shown route, computed once instead of at every step of the simulation.
    @State private var line: [CLLocationCoordinate2D] = []
    @Environment(\.scenePhase) private var phase
    @State private var mapLoaded = true
    @State private var restoring = false
    @Environment(\.openURL) private var openURL

    private var nextTarget: PickTarget {
        if planner.mode == .fixed { return .fixed }
        return planner.start == nil ? .start : .destination
    }

    private var searchTitle: String {
        switch planner.picking == .none ? nextTarget : planner.picking {
        case .start: return "Start wählen"
        case .destination: return "Ziel wählen"
        case .waypoint: return "Zwischenpunkt wählen"
        default: return "Ort wählen"
        }
    }

    // MARK: Actions

    private func compute() {
        planner.compute(settings: model.settings) { model.roadsLoaded($0) }
        Task {
            // Show the whole route as soon as it is there.
            for _ in 0..<400 where planner.preview == nil && planner.busy { try? await Task.sleep(for: .milliseconds(100)) }
            if let p = planner.preview, showsPlanner { focus(on: p) }
        }
    }

    private func start(_ trip: SavedTrip) {
        guard model.hasPairing else { return }
        launch = Launch(mode: PlanMode(trip.mode), destination: trip.plan?.endName ?? trip.destination.name)
        followVehicle = true
        planning = false
        if trip.mode == nil { model.startFixed(Place(trip.destination)) } else { model.startRoute(trip) }
    }

    private func continueFromHere() {
        guard let c = engine.place else { return }
        var name = "Mein Standort"
        if engine.sample?.phase == .finished, let end = engine.destinationName { name = end }
        else if let p = planner.fixedPlace, Geo.distance(p.coordinate, c) < 30 { name = p.name }
        planner.depart(from: Place(name: name, coordinate: c))
        panelExpanded = true
        planning = true
    }

    private func show(_ trip: SavedTrip) {
        if let plan = trip.plan { focus(on: plan) } else {
            camera = .region(MKCoordinateRegion(center: trip.destination.coordinate.cl, latitudinalMeters: 3000, longitudinalMeters: 3000))
        }
    }

    /// In the simulator on Intel the buildings of Apple's map crash (division by zero) and are slow.
    /// The satellite picture has none.
    private static var flat: Bool {
        #if targetEnvironment(simulator) && arch(x86_64)
        return true
        #else
        return false
        #endif
    }

    private func driveCamera(at c: Coordinate) -> MapCameraPosition {
        let distance: Double
        switch engine.plan?.mode {
        case .train: distance = 6000
        case .driving: distance = 2200
        case .cycling: distance = 1500
        default: distance = 900
        }
        return .camera(MapCamera(centerCoordinate: c.cl, distance: distance, pitch: engine.plan == nil || Self.flat ? 0 : 45))
    }

    // MARK: Map

    private var displayedPlan: RoutePlan? { planning ? planner.preview : engine.plan ?? planner.preview }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let plan = displayedPlan {
                    MapPolyline(coordinates: line)
                        .stroke(.white, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: line)
                        .stroke(plan.mode.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    ForEach(plan.stations) { stop in
                        Annotation(stop.name, coordinate: stop.coordinate.cl) {
                            Circle().fill(.white).frame(width: 14, height: 14)
                                .overlay(Circle().stroke(plan.mode.tint, lineWidth: 4))
                                .shadow(radius: 1)
                        }
                    }
                }
                ForEach(planner.waypoints) { w in
                    Marker(w.name, systemImage: "smallcircle.filled.circle", coordinate: w.coordinate.cl).tint(.gray)
                }
                if showsPlanner {
                    if planner.mode == .fixed {
                        if let f = planner.fixedPlace { Marker(f.name, systemImage: "mappin", coordinate: f.coordinate.cl).tint(.red) }
                    } else {
                        // The vehicle already marks a start "from here".
                        if let s = planner.start, engine.simulated.map({ Geo.distance($0, s.coordinate) > 30 }) ?? true { Marker(s.name, systemImage: "flag", coordinate: s.coordinate.cl).tint(.green) }
                        if let d = planner.destination { Marker(d.name, systemImage: "flag.checkered", coordinate: d.coordinate.cl).tint(.red) }
                    }
                } else if let plan = engine.plan, let end = plan.path.points.last {
                    Marker(plan.endName ?? "Ziel", systemImage: "flag.checkered", coordinate: end.cl).tint(.red)
                }
                if let c = engine.simulated {
                    Annotation("", coordinate: c.cl) {
                        VehicleMarker(mode: engine.plan?.mode, course: engine.sample?.course ?? 0,
                                      moving: (engine.sample?.speed ?? 0) > 0, confirmed: engine.isConfirmed)
                    }
                }
            }
            .mapStyle(Self.flat ? .imagery(elevation: .flat) : .standard(pointsOfInterest: .including([.publicTransport])))
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            // Keeps the camera centre, compass and legal text clear of the floating panels.
            .safeAreaPadding(.top, 62)
            .safeAreaPadding(.bottom, panelHeight + 10)
            .onTapGesture { point in
                guard planner.picking != .none || (showsPlanner && planner.mode == .fixed),
                      let c = proxy.convert(point, from: .local) else { return }
                if planner.mode == .fixed && planner.picking == .none { planner.picking = .fixed }
                planner.place(Coordinate(c))
            }
            .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { _ in if followVehicle { followVehicle = false } })
            .ignoresSafeArea(edges: .top)
        }
    }

    /// Keeps the clock readable over street names.
    private var statusBarFade: some View {
        GeometryReader { geo in
            let height = geo.safeAreaInsets.top + 8
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: height)
                .offset(y: -geo.safeAreaInsets.top)
        }
        .allowsHitTesting(false)
    }

    // MARK: Top

    private var topBar: some View {
        GlassGroup {
            HStack(spacing: 10) {
                if !showsPlanner {
                    Spacer(minLength: 0)
                } else {
                    Button { showSearch = true } label: {
                        Label("Ort suchen", systemImage: "magnifyingglass")
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .frame(height: 50)
                            .contentShape(Capsule())
                            .glass(in: Capsule(), interactive: true)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    roundButton("star.fill", color: .yellow, label: "Favoriten und Verlauf") { showTrips = true }
                        .transition(.scale.combined(with: .opacity))
                }
                roundButton(followVehicle ? "location.fill" : "location", color: Theme.accent, label: "Auf Standort zentrieren") {
                    followVehicle = true
                    withAnimation(.smooth) {
                        camera = engine.simulated.map(driveCamera) ?? .userLocation(fallback: .automatic)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private func roundButton(_ icon: String, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 50, height: 50)
                .contentShape(Circle())
                .glass(in: Circle(), interactive: true)
        }
        .accessibilityLabel(label)
    }

    /// What the user should do or know right now.
    @ViewBuilder
    private var notices: some View {
        if let step = engine.mobileStep { MobileDataCard(step: step) }
        // One at a time, otherwise the buttons below slide out of the picture on a small iPhone.
        if engine.mobileStep == nil, engine.permissionDenied, engine.isRunning {
            NoticeCard(icon: "location.slash.fill", color: .orange, title: "Ortungsdienste erlauben",
                       text: "Sonst kann iOS RouteSim im Hintergrund anhalten, und der Standort geht verloren.",
                       button: "Einstellungen") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
        if engine.clearProblem, !engine.isRunning {
            NoticeCard(icon: "location.slash.fill", color: .orange, title: "Echter Standort noch nicht zurück",
                       text: "Das iPhone hat das Zurücksetzen noch nicht bestätigt.", button: restoring ? nil : "Zurücksetzen") {
                restoring = true
                model.turnOnVPN(force: true)
                Task {
                    await engine.restoreRealLocation()
                    restoring = false
                }
            }
        }
    }

    private var pickBanner: some View {
        HStack {
            Image(systemName: "hand.tap.fill").foregroundStyle(Theme.accent)
                .symbolEffect(.pulse, options: .repeating)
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
        case .fixed: return "Tippe auf den gewünschten Standort"
        case .start: return "Tippe auf den Start"
        case .destination: return "Tippe auf das Ziel"
        case .waypoint: return "Tippe deine Zwischenpunkte an"
        case .none: return ""
        }
    }

    // MARK: Bottom

    @ViewBuilder
    private var bottomPanel: some View {
        if !showsPlanner {
            LiveHUD(onContinue: continueFromHere).transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            GlassGroup {
                VStack(spacing: 10) {
                    if planning { stayBanner }
                    modeBar
                    planCard
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var stayBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "location.fill").foregroundStyle(.green).symbolEffect(.pulse, options: .repeating)
            Text("Dein Standort bleibt aktiv").font(.subheadline.weight(.medium))
            Spacer(minLength: 4)
            Button("Zurück") { planning = false }.font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glass(in: Capsule())
    }

    private var planCard: some View {
        VStack(spacing: 14) {
            Button {
                withAnimation(.smooth) { panelExpanded.toggle() }
            } label: {
                Capsule().fill(.secondary.opacity(0.4)).frame(width: 38, height: 5)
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
                if !model.hasPairing { pairingHint }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, panelExpanded ? 16 : 10)
        .glassCard()
        .animation(.smooth(duration: 0.3), value: planner.preview?.name)
        .animation(.smooth(duration: 0.3), value: planner.busy)
        .animation(.smooth(duration: 0.3), value: planner.fixedPlace)
    }

    /// Fixed place or a way to travel; the selected one shows its name.
    private var modeBar: some View {
        HStack(spacing: 2) {
            ForEach(PlanMode.allCases) { m in
                let selected = planner.mode == m
                Button {
                    withAnimation(.snappy) {
                        planner.select(m)
                        panelExpanded = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: m.systemImage)
                            .symbolEffect(.bounce, value: selected)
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

    @ViewBuilder
    private var fixedSection: some View {
        if let place = planner.fixedPlace {
            HStack(spacing: 12) {
                IconBadge(systemImage: "mappin", color: PlanMode.fixed.tint, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(place.name).font(.headline).lineLimit(2)
                    Text(String(format: "%.4f, %.4f", place.coordinate.latitude, place.coordinate.longitude))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                favoriteButton
            }
            startButton("Standort setzen", icon: "location.fill")
        } else {
            emptyHint("Wohin soll dein Standort?", "Karte antippen oder Ort suchen", icon: "mappin", color: PlanMode.fixed.tint)
            quickPicks(fixed: true)
        }
    }

    private func emptyHint(_ title: String, _ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: icon, color: color, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// Favourites first, then what was used last.
    @ViewBuilder
    private func quickPicks(fixed: Bool) -> some View {
        let all = trips.library.favorites + trips.library.history.filter { !$0.favorite }
        let list = all.filter { fixed ? $0.mode == nil : $0.mode == planner.mode.travel }.prefix(6)
        if !list.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(list)) { trip in
                        Button {
                            planner.load(trip, settings: model.settings) { model.roadsLoaded($0) }
                            show(trip)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: trip.favorite ? "star.fill" : "clock.arrow.circlepath")
                                    .foregroundStyle(trip.favorite ? Color.yellow : Color.secondary)
                                Text(trip.name)
                            }
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: 220)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.primary.opacity(0.07), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var pairingHint: some View {
        Label("Zuerst im Tab „Verbindung“ dieses iPhone koppeln.", systemImage: "exclamationmark.circle.fill")
            .font(.footnote).foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var favoriteButton: some View {
        if let trip = planner.trip {
            let on = trips.isFavorite(trip)
            Button {
                trips.change { $0.setFavorite(!on, trip) }
            } label: {
                Image(systemName: on ? "star.fill" : "star")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(on ? Color.yellow : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: on)
                    .frame(width: 46, height: 46)
                    .background(.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? "Aus Favoriten entfernen" : "Zu Favoriten")
        }
    }

    private func startButton(_ title: String, icon: String) -> some View {
        Button {
            if let trip = planner.trip { start(trip) }
        } label: {
            Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity)
        }
        .solidButton(tint: planner.mode.tint)
        .disabled(!model.hasPairing)
    }

    @ViewBuilder
    private var routeSection: some View {
        places
        if planner.start == nil && planner.destination == nil { quickPicks(fixed: false) }

        if planner.busy {
            HStack(spacing: 10) {
                ProgressView()
                Text(planner.mode == .train ? "Suche Züge…" : "Berechne Route…").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        } else if let raw = planner.preview {
            let plan = model.settings.applied(to: raw)
            if planner.mode == .train && planner.trainOptions.count > 1 { trainPicker }
            PlanSummary(plan: plan, profile: model.settings.profile(for: plan), loadingRoads: planner.loadingRoads)
            if plan.timetable == nil { speedSlider(limited: plan.speedZones != nil) }
            HStack(spacing: 10) {
                startButton("Losfahren", icon: "play.fill")
                favoriteButton
            }
        } else if planner.request.ready {
            Button("Noch einmal versuchen", systemImage: "arrow.clockwise") { compute() }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    /// Start and destination, swap and more.
    private var places: some View {
        HStack(spacing: 6) {
            VStack(spacing: 0) {
                placeRow(icon: "flag.fill", color: .green, place: planner.start, placeholder: "Start wählen", target: .start)
                if !planner.waypoints.isEmpty {
                    Divider().padding(.leading, 54)
                    HStack(spacing: 12) {
                        IconBadge(systemImage: "smallcircle.filled.circle", color: .gray, size: 28)
                        Text(planner.waypoints.count == 1 ? "1 Zwischenpunkt" : "\(planner.waypoints.count) Zwischenpunkte")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button("Entfernen", systemImage: "xmark.circle.fill") { planner.removeWaypoints() }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                }
                Divider().padding(.leading, 54)
                placeRow(icon: "flag.checkered", color: .red, place: planner.destination, placeholder: "Ziel wählen", target: .destination)
            }
            VStack(spacing: 0) {
                Button { withAnimation(.snappy) { planner.swap() } } label: {
                    Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 46)
                }
                .disabled(planner.start == nil && planner.destination == nil)
                .accessibilityLabel("Start und Ziel tauschen")
                moreMenu
            }
            .font(.body.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var moreMenu: some View {
        Menu {
            if planner.mode != .train {
                Toggle("Straßen folgen", systemImage: "road.lanes", isOn: Binding(get: { planner.followStreets }, set: { planner.setFollowStreets($0) }))
                Button("Zwischenpunkte setzen", systemImage: "plus.circle") {
                    pickingOnMap = true
                    planner.picking = .waypoint
                }
            }
            Button("GPX importieren", systemImage: "square.and.arrow.down") { showGPXImport = true }
            Button("Zurücksetzen", systemImage: "arrow.counterclockwise", role: .destructive) { planner.clear() }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 46).contentShape(Rectangle())
        }
        .accessibilityLabel("Weitere Aktionen")
    }

    private func placeRow(icon: String, color: Color, place: Place?, placeholder: String, target: PickTarget) -> some View {
        Button {
            planner.picking = target
            showSearch = true
        } label: {
            HStack(spacing: 12) {
                IconBadge(systemImage: icon, color: color, size: 28)
                Text(place?.name ?? placeholder)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(place == nil ? Color.secondary : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func speedSlider(limited: Bool) -> some View {
        let mode = planner.mode.travel ?? .walking
        let binding = Binding<Double>(
            get: { model.settings.speed(for: mode, limited: limited) },
            set: { model.settings.setSpeed($0.rounded(), for: mode, limited: limited) }
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(limited ? "Höchstens" : "Geschwindigkeit").font(.subheadline)
                Spacer()
                Text("\(Int(binding.wrappedValue)) km/h")
                    .font(.system(.headline, design: .rounded).monospacedDigit())
                    .foregroundStyle(mode.tint)
                    .contentTransition(.numericText(value: binding.wrappedValue))
            }
            Slider(value: binding, in: mode.speedRangeKmh, step: 1).tint(mode.tint)
                .accessibilityLabel(limited ? "Höchsttempo" : "Geschwindigkeit")
        }
    }

    private var trainPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(planner.trainOptions) { c in
                    let selected = planner.preview == c.plan
                    Button {
                        withAnimation(.snappy) { planner.choose(c.plan) }
                        focus(on: c.plan)
                    } label: {
                        TrainOption(candidate: c, byTime: model.settings.trainTimetable)
                            .background(selected ? TravelMode.train.tint.opacity(0.22) : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(TravelMode.train.tint, lineWidth: selected ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .scrollClipDisabled()
    }

    private func focus(on plan: RoutePlan) {
        let pts = plan.path.points
        guard let first = pts.first else { return }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for p in pts {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        // A little further north: the pins stand on top of their places.
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + (maxLat - minLat) * 0.15, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max(0.005, (maxLat - minLat) * 1.9), longitudeDelta: max(0.005, (maxLon - minLon) * 1.5))
        followVehicle = false
        withAnimation(.smooth) { camera = .region(MKCoordinateRegion(center: center, span: span)) }
    }
}

/// One connection in the train picker.
private struct TrainOption: View {
    let candidate: RailRoute.Candidate
    let byTime: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if byTime, let t = candidate.plan.timetable {
                HStack(spacing: 5) {
                    Text(t.departure, style: .time)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    Text(t.arrival, style: .time)
                }
                .font(.headline.monospacedDigit())
                // The operator does not fit; it is in the description without times.
                Text(candidate.title.components(separatedBy: " · ").first ?? candidate.title)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(formatDuration(t.arrival.timeIntervalSince(t.departure))) · \(stopsText)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            } else {
                Text(candidate.title).font(.subheadline.bold()).lineLimit(1)
                Text(candidate.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(width: byTime && candidate.plan.timetable != nil ? 156 : 190, alignment: .leading)
        .padding(12)
    }

    private var stopsText: String {
        let n = candidate.plan.stations.count
        return n == 0 ? "direkt" : n == 1 ? "1 Halt" : "\(n) Halte"
    }
}

struct VehicleMarker: View {
    let mode: TravelMode?
    let course: Double
    let moving: Bool
    let confirmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = confirmed ? (mode?.tint ?? Theme.accent) : .orange
        ZStack {
            Circle().fill(color.opacity(0.22)).frame(width: 60, height: 60)
                .phaseAnimator(moving && !reduceMotion ? [0.75, 1.15] : [1]) { view, scale in
                    view.scaleEffect(scale)
                } animation: { _ in .easeInOut(duration: 1.1) }
            Circle().fill(Theme.gradient(color)).frame(width: 36, height: 36)
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            Image(systemName: mode == nil ? "location.fill" : "location.north.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(mode == nil ? 0 : course))
        }
        .animation(.smooth, value: confirmed)
    }
}

struct PlanSummary: View {
    let plan: RoutePlan
    let profile: MotionProfile
    var loadingRoads = false
    @State private var duration: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Label(kilometres(plan.length), systemImage: "ruler")
                if plan.mode == .train { Label(plan.stations.count == 1 ? "1 Halt" : "\(plan.stations.count) Halte", systemImage: "tram") }
                if let d = plan.timetable.map({ $0.arrival.timeIntervalSince($0.departure) }) ?? duration {
                    Label(formatDuration(d), systemImage: "clock")
                }
                Spacer(minLength: 0)
            }
            if loadingRoads {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Tempolimits werden geladen…")
                }
            } else if plan.speedZones != nil {
                Label(plan.signalCount == 0 ? "Echte Tempolimits" : "Echte Tempolimits · \(plan.signalCount) \(plan.signalCount == 1 ? "rote Ampel" : "rote Ampeln")",
                      systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let t = plan.timetable, t.arrival > Date() {
                Label(t.departure > Date() ? "Fährt nach Fahrplan ab \(clockTime(t.departure))" : "Zug ist schon unterwegs, du steigst mittendrin ein",
                      systemImage: "calendar.badge.clock").foregroundStyle(plan.mode.tint)
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .task(id: "\(plan.name)\(plan.length)\(profile.cruiseKmh) \(profile.lateralAcceleration)\(plan.stops.count)\(plan.speedZones?.count ?? 0)") {
            guard plan.timetable == nil else { return }
            let p = plan, prof = profile
            try? await Task.sleep(for: .milliseconds(200)) // while the slider moves
            guard !Task.isCancelled else { return }
            let d = await Task.detached(priority: .utility) { TravelTimes(plan: p, profile: prof).total }.value
            if !Task.isCancelled { duration = d }
        }
    }
}

/// "06:33", as in a timetable.
func clockTime(_ date: Date) -> String {
    date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
}

func formatDuration(_ s: Double) -> String {
    let total = Int(s.rounded())
    let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
    if h > 0 { return "\(h) h \(m) min" }
    if m > 0 { return m < 10 ? "\(m) min \(sec) s" : "\(m) min" }
    return "\(sec) s"
}
