import ActivityKit
import Foundation

/// Shows a car or train drive in the Dynamic Island and on the lock screen. Every call is
/// safe when Live Activities are off or the extension was removed while signing.
@MainActor
final class DriveLiveActivity {
    typealias State = DriveActivityAttributes.ContentState
    private typealias SystemActivity = ActivityKit.Activity<DriveActivityAttributes>

    private var activity: SystemActivity?
    private var shown: State?
    private var shownAt = Date.distantPast
    /// Updates run one after another, otherwise an old state could win.
    private var tail: Task<Void, Never>?

    var isActive: Bool { activity?.activityState == .active || activity?.activityState == .stale }

    var wasDismissed: Bool { activity?.activityState == .dismissed }

    static func endAll() {
        for a in SystemActivity.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Only works while the app is in the foreground.
    func start(_ attributes: DriveActivityAttributes, state: State) {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? SystemActivity.request(attributes: attributes, content: content(state), pushType: nil)
        shown = state
        shownAt = Date()
    }

    /// Called every second; passes on only what is worth an update.
    func update(_ state: State) {
        guard let activity else { return }
        let age = Date().timeIntervalSince(shownAt)
        // While standing nothing changes; a sign of life keeps the display from going stale.
        guard state != shown || age > 45 else { return }
        let important = state.status != shown?.status || state.paused != shown?.paused
            || state.finished != shown?.finished || state.next != shown?.next || state.limit != shown?.limit
        guard important ? age >= 1 : age >= 2.5 else { return }
        shown = state
        shownAt = Date()
        let new = content(state), previous = tail
        tail = Task {
            await previous?.value
            await activity.update(new)
        }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        shown = nil
        let previous = tail
        tail = Task {
            await previous?.value
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(120))
    }
}
