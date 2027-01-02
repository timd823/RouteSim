import AVFoundation
import Foundation

/// Plays silence, so that iOS keeps the app awake in the background.
///
/// Everything happens on a queue of its own: when the audio service of iOS hangs, a call may take
/// many seconds, and the app and the location must go on meanwhile. And it is the simple player,
/// not AVAudioEngine: that one ends the whole app when the audio service does not answer in time.
final class SilentAudio: @unchecked Sendable {
    private let queue = DispatchQueue(label: "routesim.audio", qos: .utility)
    // Only used on the queue.
    private var player: AVAudioPlayer?
    private var wanted = false
    private var lastError: String?

    /// Called on any thread.
    var onLog: (@Sendable (String) -> Void)?

    init() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(reset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    func start() {
        queue.async { [self] in
            wanted = true
            play()
        }
    }

    func stop() {
        queue.async { [self] in
            guard wanted || player != nil else { return }
            wanted = false
            player?.stop()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    /// Goes on if iOS has stopped it meanwhile.
    func check() {
        queue.async { [self] in if wanted { play() } }
    }

    private func play() {
        guard player?.isPlaying != true else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try self.player ?? AVAudioPlayer(data: Self.silence, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            player.volume = 0
            self.player = player
            guard player.play() else { throw DeviceError(message: "Wiedergabe startet nicht", code: -5) }
            lastError = nil
        } catch {
            // Normal during a call. The location keeps the app awake; check() tries again.
            player = nil
            let text = error.localizedDescription
            if text != lastError { onLog?("Hintergrund-Audio: \(text)") }
            lastError = text
        }
    }

    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
        check()
    }

    @objc private func reset() {
        queue.async { [self] in
            // The old player is dead.
            player = nil
            if wanted { play() }
        }
    }

    /// Ten seconds of a WAV file: mono, 16 bit, 8 kHz.
    private static let silence: Data = {
        let rate: UInt32 = 8000, size = rate * 2 * 10
        var wav = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); add(36 + size)
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16))
        add(UInt16(1)); add(UInt16(1)); add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); add(size)
        wav.append(Data(count: Int(size)))
        return wav
    }()
}
