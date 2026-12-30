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
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var audioWanted = false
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
    }

    var permissionPending: Bool { manager.authorizationStatus == .notDetermined }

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
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") != nil {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        audioWanted = audio
        if audio { startAudio() } else { stopAudio() }
    }

    func stop() {
        isActive = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        audioWanted = false
        stopAudio()
    }

    func setAudio(_ on: Bool) {
        guard isActive else { return }
        audioWanted = on
        if on { startAudio() } else { stopAudio() }
    }

    // MARK: Location

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { onReportedLocation?(last) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onLog?("Standortdienst: \(error.localizedDescription)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isActive { manager.startUpdatingLocation() }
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
            player.play()
            self.engine = engine
            self.player = player
        } catch {
            onLog?("Hintergrund-Audio: \(error.localizedDescription)")
        }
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
        if type == .ended && audioWanted {
            DispatchQueue.main.async { [weak self] in
                self?.stopAudio()
                self?.startAudio()
            }
        }
    }

    @objc private func mediaReset() {
        guard audioWanted else { return }
        DispatchQueue.main.async { [weak self] in
            self?.engine = nil
            self?.player = nil
            self?.startAudio()
        }
    }
}
