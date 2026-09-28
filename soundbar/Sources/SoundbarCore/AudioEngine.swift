import Foundation

/// UI-facing engine abstraction. Lets MixerView run unchanged across phases:
/// mock (Phase 1) -> detector-only (Phase 2) -> real taps (Phase 3).
@MainActor
public protocol AudioEngine: AnyObject {
    var apps: [AppAudioInfo] { get }
    var devices: [AudioDeviceInfo] { get }
    var masterVolume: Float { get }
    var tapError: String? { get }
    /// True when the optional virtual output (Proxy Audio Device) is installed.
    var audioSupportInstalled: Bool { get }
    var onChange: (() -> Void)? { get set }

    func refresh()
    func setVolume(_ volume: Float, for key: String)
    func setMuted(_ muted: Bool, for key: String)
    func setMasterVolume(_ volume: Float)
    func selectOutputDevice(_ device: AudioDeviceInfo)
    func start()
    func stop()
}

public extension AudioEngine {
    /// Engines without a virtual output report audio support as available.
    var audioSupportInstalled: Bool { true }
}
