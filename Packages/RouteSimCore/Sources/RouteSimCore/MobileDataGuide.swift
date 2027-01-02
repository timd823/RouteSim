import Foundation

/// Some iPhones refuse new connections to themselves while mobile data is on, but keep one that
/// is already open. So: mobile data off for a moment, connect, mobile data on again. This
/// decides which of these steps to show.
public struct MobileDataGuide: Sendable, Equatable {
    public enum Step: String, Sendable, Equatable {
        case switchOff, connecting, switchOn, done
    }
    public enum Network: Sendable, Equatable { case cellular, wifi, none }

    public private(set) var step: Step?

    public init() {}

    /// Returns true when the step changed. `connected` = the tunnel stands, `tried` = connecting over mobile data has failed.
    @discardableResult
    public mutating func update(running: Bool, connected: Bool, tried: Bool, network: Network) -> Bool {
        let old = step
        step = next(running: running, connected: connected, tried: tried, network: network)
        return step != old
    }

    /// The last step was shown long enough.
    public mutating func finish() { if step == .done { step = nil } }

    private func next(running: Bool, connected: Bool, tried: Bool, network: Network) -> Step? {
        guard running else { return nil }
        switch network {
        case .wifi:
            return nil
        case .cellular:
            if connected { return step == .switchOn || step == .done ? .done : nil }
            return tried || step != nil ? .switchOff : nil
        case .none:
            guard step != nil else { return nil }
            return connected ? .switchOn : .connecting
        }
    }
}
