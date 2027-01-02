import AVFoundation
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
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var audioWanted = false
    /// Keeps the location running in the background also with the permission "while using".
    private var activitySession: CLBackgroundActivitySession?
    private var lastAudioError: String?
    private(set) var isActive = false

    /// Called on the main thread with the location iOS reports to apps.
    var onReportedLocation: ((CLLocation) -> Void)?
    var onLog: ((String) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterrupted(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mediaReset),
                                               name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioStopped),
                                               name: .AVAudioEngineConfigurationChange, object: nil)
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
        audioWanted = audio
        if audio { startAudio() } else { stopAudio() }
    }

    func stop() {
        isActive = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        activitySession?.invalidate()
        activitySession = nil
        manager.allowsBackgroundLocationUpdates = false
        audioWanted = false
        stopAudio()
    }

    func setAudio(_ on: Bool) {
        guard isActive else { return }
        audioWanted = on
        if on { startAudio() } else { stopAudio() }
    }

    /// Called now and then: puts back whatever iOS has switched off meanwhile.
    func check(locationIsStale: Bool) {
        guard isActive else { return }
        if locationIsStale { manager.startUpdatingLocation() }
        if audioWanted, engine?.isRunning != true { restartAudio() }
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

    // MARK: Silent audio

    private func startAudio() {
        guard engine == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return }
            buffer.frameLength = 44_100 // zero-filled = silence
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            // With a stopped engine (headphones or a call just now) play() would end the app.
            guard engine.isRunning else { return }
            player.play()
            self.engine = engine
            self.player = player
            lastAudioError = nil
        } catch {
            // Normal during a call. The location keeps the app awake; check() tries again.
            let text = error.localizedDescription
            if text != lastAudioError { onLog?("Hintergrund-Audio: \(text)") }
            lastAudioError = text
        }
    }

    /// Without giving up the audio session in between, other apps would notice that.
    private func restartAudio() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        startAudio()
    }

    private func stopAudio() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    @objc private func audioInterrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended { audioStopped() }
    }

    @objc private func audioStopped() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.audioWanted, self.engine?.isRunning != true else { return }
            self.restartAudio()
        }
    }

    @objc private func mediaReset() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.audioWanted else { return }
            // The old objects are dead, do not touch them any more.
            self.engine = nil
            self.player = nil
            self.startAudio()
        }
    }
}
