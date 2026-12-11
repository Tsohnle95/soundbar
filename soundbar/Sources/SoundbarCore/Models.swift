import CoreAudio
import Foundation

/// One sounding app row in the mixer.
///
/// Rows are keyed by a stable app identity (bundle ID, or `pid:<pid>` fallback)
/// and carry every HAL output process that belongs to the app, so a browser or
/// Electron app whose audio comes from a helper process is still one slider.
public struct AppAudioInfo: Identifiable, Hashable, Sendable {
    /// Stable identity across refreshes and launches.
    public let key: String
    public var id: String { key }
    public var bundleID: String?
    public var appName: String
    /// Every process currently producing output for this app.
    public var pids: [pid_t]
    public var volume: Float // 0.0 ... 1.0 (1.0 = 100%, the output's ceiling)
    public var isMuted: Bool

    public init(
        key: String,
        bundleID: String? = nil,
        appName: String,
        pids: [pid_t],
        volume: Float = 1.0,
        isMuted: Bool = false
    ) {
        self.key = key
        self.bundleID = bundleID
        self.appName = appName
        self.pids = pids
        self.volume = volume
        self.isMuted = isMuted
    }

    /// Identity for a bundle ID, or a per-process fallback for bundle-less clients.
    public static func identity(bundleID: String?, pid: pid_t) -> String {
        bundleID ?? "pid:\(pid)"
    }
}

/// Output device for the header picker.
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public var name: String
    public var uid: String
    public var isDefault: Bool
    /// Whether the device has a settable system volume (volume keys/HUD work).
    public var hasSettableVolume: Bool

    public init(
        id: AudioObjectID,
        name: String,
        uid: String,
        isDefault: Bool = false,
        hasSettableVolume: Bool = true
    ) {
        self.id = id
        self.name = name
        self.uid = uid
        self.isDefault = isDefault
        self.hasSettableVolume = hasSettableVolume
    }
}
