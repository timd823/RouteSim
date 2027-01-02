import Foundation
import UserNotifications

/// Tells the user when RouteSim no longer runs although it should. The notification is always
/// planned three minutes ahead and moved on while the app lives, so it also comes when iOS
/// ends the app without a word.
enum Sentinel {
    private static let id = "routesim.sentinel"
    private static let center = UNUserNotificationCenter.current()

    static func extend() { plan(after: 180) }

    /// The app is being closed right now.
    static func fire() { plan(after: 1) }

    static func off() {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    private static func plan(after seconds: Double) {
        let content = UNMutableNotificationContent()
        content.title = "RouteSim läuft nicht mehr"
        content.body = "Dein simulierter Standort wird nicht mehr gehalten. Tippe hier, dann geht es sofort weiter."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.add(UNNotificationRequest(identifier: id, content: content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}

/// The protocol in the tab "Verbindung". Kept in a file, so that it still shows in the morning
/// what happened at night.
final class Journal {
    static let limit = 400
    private let url: URL
    private let queue = DispatchQueue(label: "routesim.journal", qos: .utility)
    private let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM. HH:mm:ss"
        return f
    }()

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("protokoll.txt")
    }

    func load() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > Self.limit else { return lines }
        // It only grows while the app runs; cut it here.
        let rest = Array(lines.suffix(Self.limit))
        let data = Data((rest.joined(separator: "\n") + "\n").utf8)
        queue.async { [url] in try? data.write(to: url, options: .atomic) }
        return rest
    }

    /// Returns the line with date and time.
    func add(_ text: String) -> String {
        let line = "\(format.string(from: Date()))  \(text.replacingOccurrences(of: "\n", with: " "))"
        queue.async { [url] in
            let data = Data((line + "\n").utf8)
            if let file = try? FileHandle(forWritingTo: url) {
                defer { try? file.close() }
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
        return line
    }
}
