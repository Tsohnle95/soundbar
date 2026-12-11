import Foundation

/// Phase 1: in-memory engine for UI development, previews, and `swift build` without TCC.
@MainActor
public final class MockEngine: AudioEngine {
    public var apps: [AppAudioInfo] = [
        AppAudioInfo(key: "com.apple.Music", bundleID: "com.apple.Music", appName: "Music", pids: [101], volume: 0.8, isMuted: false),
        AppAudioInfo(key: "com.google.Chrome", bundleID: "com.google.Chrome", appName: "Chrome", pids: [202], volume: 0.4, isMuted: false),
        AppAudioInfo(key: "us.zoom.xos", bundleID: "us.zoom.xos", appName: "Zoom", pids: [303], volume: 1.0, isMuted: true),
    ]
    public var devices: [AudioDeviceInfo] = [
        AudioDeviceInfo(id: 1, name: "MacBook Pro Speakers", uid: "builtin", isDefault: true),
        AudioDeviceInfo(id: 2, name: "AirPods Pro", uid: "airpods", isDefault: false),
    ]
    public var masterVolume: Float = 0.7
    public var tapError: String? = nil
    public var onChange: (() -> Void)?

    public init() {}
    public func start() {}
    public func stop() {}
    public func refresh() { onChange?() }

    public func setVolume(_ volume: Float, for key: String) {
        guard let i = apps.firstIndex(where: { $0.key == key }) else { return }
        apps[i].volume = min(GainMath.maxGain, max(0.0, volume))
        onChange?()
    }
    public func setMuted(_ muted: Bool, for key: String) {
        guard let i = apps.firstIndex(where: { $0.key == key }) else { return }
        apps[i].isMuted = muted
        onChange?()
    }
    public func setMasterVolume(_ volume: Float) {
        masterVolume = min(1.0, max(0.0, volume))
        onChange?()
    }
    public func selectOutputDevice(_ device: AudioDeviceInfo) {
        devices = devices.map { d in
            var m = d; m.isDefault = (d.id == device.id); return m
        }
        onChange?()
    }
}
