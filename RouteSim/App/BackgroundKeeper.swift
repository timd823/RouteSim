import CoreLocation
import Foundation

/// Keeps the app running while a simulation is active, so the connection to the
/// device (and with it the simulated location) does not end when the screen locks.
///
/// - Background location updates are the main mechanism (UIBackgroundModes: location).
///   As a bonus they report what the iPhone currently believes its location is,
///   which the UI uses to confirm the simulation is really applied.
/// - Optional silent audio is a second keep-alive for long sessions.
/// - Should iOS end the app all the same (memory, a crash), monitoring significant changes of
///   the location lets iOS start it again in the background, and it continues.
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let audio = SilentAudio()
    /// Keeps the location running in the background also with the permission "while using".
    private var activitySession: CLBackgroundActivitySession?
    private(set) var isActive = false

    /// Called on the main thread with the location iOS reports to apps.
    var onReportedLocation: ((CLLocation) -> Void)?
    var onLog: (@Sendable (String) -> Void)? {
        didSet { audio.onLog = onLog }
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
    }

    var permissionPending: Bool { manager.authorizationStatus == .notDetermined }
    /// Without it iOS may suspend the app in the background.
    var permissionDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }
    /// Called on the main thread when the user changed the permission.
    var onPermission: (() -> Void)?

    func requestPermission() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestAlwaysAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    func start(audio: Bool) {
        isActive = true
        requestPermission()
        if (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") == true {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if CLLocationManager.significantLocationChangeMonitoringAvailable() {
            manager.startMonitoringSignificantLocationChanges()
        }
        if activitySession == nil { activitySession = CLBackgroundActivitySession() }
        setAudio(audio)
    }

    func stop() {
        isActive = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        activitySession?.invalidate()
        activitySession = nil
        manager.allowsBackgroundLocationUpdates = false
        audio.stop()
    }

    func setAudio(_ on: Bool) {
        guard isActive else { return }
        if on { audio.start() } else { audio.stop() }
    }

    /// Called now and then: puts back whatever iOS has switched off meanwhile.
    func check(locationIsStale: Bool) {
        guard isActive else { return }
        if locationIsStale { manager.startUpdatingLocation() }
        audio.check()
    }

    // MARK: Location

    private var lastLocationError = ""
    private var lastLocationErrorAt = Date.distantPast

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { onReportedLocation?(last) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // "Unknown" only means: none at the moment, iOS keeps trying.
        let unknown = (error as? CLError)?.code == .locationUnknown
        let text = unknown ? "iOS hat gerade keinen Standort" : error.localizedDescription
        // The same again only after some minutes.
        guard text != lastLocationError || Date().timeIntervalSince(lastLocationErrorAt) > 300 else { return }
        lastLocationErrorAt = Date()
        lastLocationError = text
        onLog?("Standortdienst: \(text)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isActive { manager.startUpdatingLocation() }
        onPermission?()
    }
}
