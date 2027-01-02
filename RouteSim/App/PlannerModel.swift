import Foundation
import MapKit
import RouteSimCore
import SwiftUI

enum PlanMode: String, CaseIterable, Identifiable {
    case fixed, walking, cycling, driving, train

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fixed: return "Fest"
        default: return travel!.title
        }
    }
    var systemImage: String {
        switch self {
        case .fixed: return "mappin.and.ellipse"
        default: return travel!.systemImage
        }
    }
    var travel: TravelMode? {
        switch self {
        case .fixed: return nil
        case .walking: return .walking
        case .cycling: return .cycling
        case .driving: return .driving
        case .train: return .train
        }
    }

    init(_ mode: TravelMode?) { self = mode.flatMap { PlanMode(rawValue: $0.rawValue) } ?? .fixed }
}

enum PickTarget: Equatable {
    case none, fixed, start, destination, waypoint
}

/// UI state for choosing places and building a route.
@MainActor
final class PlannerModel: ObservableObject {
    @Published private(set) var mode: PlanMode = .fixed
    @Published var picking: PickTarget = .none
    @Published var fixedPlace: Place?
    @Published private(set) var start: Place?
    @Published private(set) var destination: Place?
    /// Extra points for "own route" (between start and destination).
    @Published private(set) var waypoints: [Place] = []
    @Published private(set) var followStreets = true
    @Published private(set) var preview: RoutePlan?
    @Published private(set) var trainOptions: [RailRoute.Candidate] = []
    @Published private(set) var busy = false
    /// Speed limits are still on their way; the route can start already.
    @Published private(set) var loadingRoads = false
    @Published var message: String?

    private var lastTravel: PlanMode = .walking
    /// Name of the imported GPX track that `preview` shows.
    private var track: String?
    private var work: Task<Void, Never>?
    private var roads: Task<Void, Never>?

    /// Everything that needs a new route when it changes.
    struct Request: Equatable {
        var mode: PlanMode
        var points: [UUID]
        var followStreets: Bool
        var ready: Bool
    }
    var request: Request {
        Request(mode: mode, points: ([start] + waypoints + [destination]).compactMap { $0?.id }, followStreets: followStreets,
                ready: preview == nil && picking == .none && start != nil && destination != nil && mode != .fixed)
    }

    // MARK: Changes

    func select(_ new: PlanMode) {
        guard new != mode else { return }
        // A track from a file stays; only how it is travelled changes.
        let kept = track.flatMap { name in new == .fixed ? nil : preview.map { (name, $0) } }
        mode = new
        if new != .fixed { lastTravel = new }
        picking = .none
        discard()
        if let (name, plan) = kept, let travel = new.travel {
            track = name
            preview = RoutePlan(name: plan.name, mode: travel, path: plan.path, stops: plan.stations,
                                startName: plan.startName, endName: plan.endName)
        }
    }

    func set(_ place: Place, as target: PickTarget) {
        switch target {
        case .fixed: fixedPlace = place
        case .start: start = place
        case .destination: destination = place
        case .waypoint: waypoints.append(place)
        case .none:
            // No explicit target: fill the next empty slot.
            if mode == .fixed { fixedPlace = place } else if start == nil { start = place } else { destination = place }
        }
        if target != .waypoint { picking = .none }
        discard()
    }

    /// A tap on the map. It counts at once, the name follows (or not, without internet).
    func place(_ c: Coordinate) {
        let place = Place(name: String(format: "%.4f, %.4f", c.latitude, c.longitude), coordinate: c)
        set(place, as: picking)
        Task {
            let name = await RoutePlanner.reverseName(c)
            func named(_ p: inout Place?) { if p?.id == place.id { p?.name = name } }
            named(&fixedPlace)
            named(&start)
            named(&destination)
            if let i = waypoints.firstIndex(where: { $0.id == place.id }) { waypoints[i].name = name }
        }
    }

    func swap() {
        (start, destination) = (destination, start)
        waypoints.reverse()
        discard()
    }

    func setFollowStreets(_ on: Bool) {
        followStreets = on
        discard()
    }

    func removeWaypoints() {
        waypoints = []
        discard()
    }

    func clear() {
        start = nil
        destination = nil
        waypoints = []
        fixedPlace = nil
        picking = .none
        discard()
    }

    /// Plans a drive from where the simulated location is right now.
    func depart(from place: Place) {
        if mode == .fixed { mode = lastTravel }
        start = place
        destination = nil
        waypoints = []
        picking = .none
        discard()
    }

    func choose(_ plan: RoutePlan) { preview = plan }

    /// Drops the calculated route, its places stay.
    private func discard() {
        work?.cancel()
        roads?.cancel()
        busy = false
        loadingRoads = false
        preview = nil
        track = nil
        trainOptions = []
        message = nil
    }

    // MARK: Saved trips

    /// What is planned right now, ready for the history or the favourites.
    var trip: SavedTrip? {
        guard let travel = mode.travel else {
            return fixedPlace.map { SavedTrip(name: $0.name, mode: nil, start: nil, destination: $0.saved) }
        }
        guard let start, let destination, let preview else { return nil }
        let name = track ?? (travel == .train ? preview.name : "\(start.name) → \(destination.name)")
        return SavedTrip(name: name, mode: travel, start: start.saved, destination: destination.saved,
                         waypoints: waypoints.map(\.saved), followStreets: followStreets, plan: preview,
                         track: track == nil ? nil : true)
    }

    func load(_ trip: SavedTrip, settings: AppSettings, roadsLoaded: @escaping (SavedTrip) -> Void) {
        mode = PlanMode(trip.mode)
        picking = .none
        discard()
        if trip.mode == nil {
            fixedPlace = Place(trip.destination)
            return
        }
        start = trip.start.map { Place($0) }
        destination = Place(trip.destination)
        waypoints = trip.waypoints.map { Place($0) }
        followStreets = trip.followStreets
        // That train is gone; look for the next one.
        if !(settings.trainTimetable && Self.departed(trip.plan)) { preview = trip.plan }
        if trip.track == true { track = trip.name }
        // Saved without limits, for example because the service was down.
        if trip.mode == .driving, trip.followStreets, settings.speedLimits, let plan = trip.plan, plan.speedZones == nil {
            loadRoads(plan, roadsLoaded)
        }
    }

    private static func departed(_ plan: RoutePlan?) -> Bool {
        plan?.timetable.map { $0.departure < Date() } ?? false
    }

    /// Back in the app after a while: the planned train may have left.
    func dropDepartedTrain(settings: AppSettings) {
        if mode == .train, settings.trainTimetable, !busy, Self.departed(preview) { discard() }
    }

    // MARK: Route

    /// `roadsLoaded` gets the trip once speed limits are known, even if it already runs.
    func compute(settings: AppSettings, roadsLoaded: @escaping (SavedTrip) -> Void) {
        guard let travel = mode.travel, let a = start, let b = destination else { return }
        discard()
        busy = true
        let points = [a] + waypoints + [b], streets = followStreets
        work = Task {
            do {
                switch travel {
                case .train:
                    let found = try await TrainSearch.search(from: a.coordinate, to: b.coordinate, radius: settings.trainSearchRadius,
                                                             byTime: settings.trainTimetable)
                    guard !Task.isCancelled else { return }
                    trainOptions = Array(found.prefix(12))
                    preview = trainOptions.first?.plan
                default:
                    let plan = streets
                        ? try await RoutePlanner.streetRoute(mode: travel, waypoints: points)
                        : RoutePlanner.manualRoute(mode: travel, waypoints: points, stopAtWaypoints: false)
                    guard !Task.isCancelled else { return }
                    preview = plan
                    if let plan, travel == .driving, streets, settings.speedLimits { loadRoads(plan, roadsLoaded) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            busy = false
        }
    }

    private func loadRoads(_ plan: RoutePlan, _ done: @escaping (SavedTrip) -> Void) {
        loadingRoads = true
        roads = Task {
            // Traffic lights always come along; the settings decide at the start.
            let full = try? await RoadData.add(to: plan, signals: true)
            guard !Task.isCancelled else { return }
            loadingRoads = false
            guard preview == plan else { return }
            if let full, full.speedZones != nil {
                preview = full
                if let trip { done(trip) }
            } else {
                message = "Tempolimits sind gerade nicht abrufbar. Es gilt dein eingestelltes Tempo."
            }
        }
    }

    func importGPX(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let parsed = try GPX.parse(try Data(contentsOf: url))
            let path = Polyline(parsed.points)
            discard()
            guard path.points.count >= 2 else {
                if let p = parsed.points.first {
                    mode = .fixed
                    fixedPlace = Place(name: parsed.name ?? "GPX-Punkt", coordinate: p)
                }
                return
            }
            var stops: [RouteStop] = []
            var minS = 0.0
            for (i, w) in parsed.waypoints.enumerated() {
                let pr = path.project(w.coordinate, from: minS)
                if pr.offset < 50 {
                    stops.append(RouteStop(id: i, name: w.name, coordinate: w.coordinate, distance: pr.s))
                    minS = pr.s
                }
            }
            if mode == .fixed { mode = .walking }
            waypoints = []
            start = Place(name: "GPX Start", coordinate: path.points.first!)
            destination = Place(name: "GPX Ziel", coordinate: path.points.last!)
            let name = parsed.name ?? url.deletingPathExtension().lastPathComponent
            track = name
            preview = RoutePlan(name: name, mode: mode.travel ?? .walking, path: path, stops: stops)
            message = "GPX geladen: \(String(format: "%.1f", locale: .current, path.length / 1000)) km, \(stops.count) Halte"
        } catch {
            message = error.localizedDescription
        }
    }
}
