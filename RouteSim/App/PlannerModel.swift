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
}

enum PickTarget: Equatable {
    case none, fixed, start, destination, waypoint
}

/// UI state for choosing places and building a route.
@MainActor
final class PlannerModel: ObservableObject {
    @Published var mode: PlanMode = .fixed
    @Published var picking: PickTarget = .none
    @Published var fixedPlace: Place?
    @Published var start: Place?
    @Published var destination: Place?
    /// Extra points for "own route" (between start and destination).
    @Published var waypoints: [Place] = []
    @Published var followStreets = true
    @Published var preview: RoutePlan?
    @Published var trainOptions: [RailRoute.Candidate] = []
    @Published var busy = false
    @Published var message: String?

    func place(_ c: Coordinate, named name: String? = nil) async {
        let resolved: String
        if let name { resolved = name } else { resolved = await RoutePlanner.reverseName(c) }
        let p = Place(name: resolved, coordinate: c)
        switch picking {
        case .fixed, .none where mode == .fixed: fixedPlace = p
        case .start: start = p
        case .destination: destination = p
        case .waypoint: waypoints.append(p)
        case .none:
            // Tap without explicit target: fill the next empty slot.
            if start == nil { start = p } else { destination = p }
        }
        if picking != .waypoint { picking = .none }
        preview = nil
        trainOptions = []
    }

    func reset() {
        preview = nil
        trainOptions = []
        waypoints = []
        message = nil
    }

    func swap() {
        (start, destination) = (destination, start)
        waypoints.reverse()
        preview = nil
        trainOptions = []
    }

    func compute(settings: AppSettings) async {
        guard let travel = mode.travel else { return }
        guard let a = start, let b = destination else {
            message = PlannerError.missingPoints.localizedDescription
            return
        }
        busy = true
        message = nil
        preview = nil
        trainOptions = []
        defer { busy = false }
        do {
            switch travel {
            case .train:
                let found = try await RoutePlanner.trainRoutes(from: a, to: b, radius: settings.trainSearchRadius)
                trainOptions = Array(found.prefix(8))
                preview = trainOptions.first?.plan
                if found.count > 1 { message = "\(found.count) Zuglinien gefunden – wähle unten eine aus." }
            default:
                let points = [a] + waypoints + [b]
                if followStreets {
                    preview = try await RoutePlanner.streetRoute(mode: travel, waypoints: points)
                } else {
                    preview = RoutePlanner.manualRoute(mode: travel, waypoints: points, stopAtWaypoints: false)
                }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func importGPX(_ url: URL, mode travel: TravelMode) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let parsed = try GPX.parse(try Data(contentsOf: url))
            let path = Polyline(parsed.points)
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
            if mode == .fixed { mode = PlanMode(rawValue: travel.rawValue) ?? .walking }
            let plan = RoutePlan(name: parsed.name ?? "GPX-Route", mode: mode.travel ?? travel, path: path, stops: stops)
            start = Place(name: "GPX Start", coordinate: path.points.first!)
            destination = Place(name: "GPX Ziel", coordinate: path.points.last!)
            preview = plan
            trainOptions = []
            message = "GPX geladen: \(String(format: "%.1f", path.length / 1000)) km, \(stops.count) Halte"
        } catch {
            message = error.localizedDescription
        }
    }
}
