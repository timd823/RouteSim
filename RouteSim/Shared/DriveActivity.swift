import ActivityKit
import AppIntents
import Foundation

/// Live Activity of a running car or train drive. Compiled into the app and the widget extension.
struct DriveActivityAttributes: ActivityAttributes, Equatable {
    struct ContentState: Codable, Hashable {
        var speed: Int
        /// km/h, nil when unknown.
        var limit: Int?
        /// "Fährt", "Hält", "Verbinde…"
        var status: String
        var next: String
        var nextArrival: Date?
        var arrival: Date?
        var progress: Double
        var paused: Bool
        var finished: Bool
    }
    var isTrain: Bool
    var destination: String
}

/// Set by the app; the buttons run in its process.
@MainActor
enum DriveControl {
    static var togglePause: (@MainActor () -> Void)?
    static var stop: (@MainActor () async -> Void)?
}

struct DrivePauseIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Fahrt anhalten oder fortsetzen"
    static var isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { DriveControl.togglePause?() }
        return .result()
    }
}

struct DriveStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Simulation stoppen"
    static var isDiscoverable = false

    func perform() async throws -> some IntentResult {
        let stop = await MainActor.run { DriveControl.stop }
        await stop?()
        return .result()
    }
}
