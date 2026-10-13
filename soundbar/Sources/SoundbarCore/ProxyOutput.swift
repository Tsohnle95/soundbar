import CoreAudio
import Foundation

/// Owns the "Sound Scroller (…)" Proxy Audio Device that Sound Scroller installs.
///
/// The virtual output forwards a single physical device and exposes a settable
/// volume, which is what gives the merged app a real "total volume" stage that
/// the keyboard volume keys, the macOS HUD, and the app slider all share.
///
/// This is a direct port of `AudioRouter.configureProxyOutputIfAvailable`, kept
/// in `SoundbarCore` so Soundbar can run without the Sound Scroller app.
public final class ProxyOutput: @unchecked Sendable {
    public static let deviceUID = "ProxyAudioDevice_UID"
    private static let boxUID = "ProxyAudioBox_UID"
    private static let configuredKey = "soundScrollerProxyOutputConfigured"
    private static let targetNameKey = "soundbar.proxyTargetName"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isInstalled: Bool { device(withUID: Self.deviceUID) != nil }

    /// Name of the physical device the proxy currently forwards to (best effort).
    public var targetName: String? {
        defaults.string(forKey: Self.targetNameKey)
    }

    /// Configures the virtual output once (forwarding target + name) without
    /// touching the system default output. Safe to call when the driver is not
    /// installed; returns a user-facing error if configuration fails.
    @discardableResult
    public func ensureConfigured() -> String? {
        guard let proxyID = device(withUID: Self.deviceUID) else {
            return nil // Driver not installed: total volume uses the real device.
        }
        guard !defaults.bool(forKey: Self.configuredKey) else { return nil }
        guard let target = preferredTarget(excluding: proxyID),
              let targetUID = deviceString(target.id, selector: kAudioDevicePropertyDeviceUID) else {
            return "Could not find an output device for the virtual output to forward to."
        }
        guard configureProxy(boxID: box(withUID: Self.boxUID), targetUID: targetUID, targetName: target.name) else {
            return "Could not route the virtual output to \(target.name)."
        }
        defaults.set(true, forKey: Self.configuredKey)
        defaults.set(target.name, forKey: Self.targetNameKey)
        return nil
    }

    /// Configures and selects the virtual output as the default output + system
    /// output. Called only when the user explicitly chooses it; the app never
    /// changes the default output on its own.
    @discardableResult
    public func ensureSelected() -> String? {
        guard let proxyID = device(withUID: Self.deviceUID) else {
            return nil // Driver not installed: total volume uses the real device.
        }
        if let err = ensureConfigured() { return err }
        guard makeDefaultOutput(proxyID) else {
            return "Could not select the virtual output as the system default."
        }
        return nil
    }

    /// Chooses the physical device the proxy should forward to: the Scarlett
    /// when present, otherwise whatever was default before the proxy existed.
    private func preferredTarget(excluding proxyID: AudioObjectID) -> (id: AudioObjectID, name: String)? {
        let devices = outputDevices()
        if let scarlett = devices.first(where: { ($0.name ?? "").localizedCaseInsensitiveContains("Scarlett Solo USB") }) {
            return (scarlett.id, scarlett.name ?? "output")
        }
        let current = defaultOutput()
        if current != kAudioObjectUnknown, current != proxyID,
           let name = deviceString(current, selector: kAudioDevicePropertyDeviceNameCFString) {
            return (current, name)
        }
        if let first = devices.first(where: { $0.id != proxyID }) {
            return (first.id, first.name ?? "output")
        }
        return nil
    }

    // MARK: - HAL

    private func defaultOutput() -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        )
        return result == noErr ? id : kAudioObjectUnknown
    }

    private func defaultSystemOutput() -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        )
        return result == noErr ? id : kAudioObjectUnknown
    }

    private func outputDevices() -> [(id: AudioObjectID, name: String?)] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard hasOutput(id) else { return nil }
            return (id: id, name: deviceString(id, selector: kAudioDevicePropertyDeviceNameCFString))
        }
    }

    private func hasOutput(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func device(withUID uid: String) -> AudioObjectID? {
        outputDevices().first {
            deviceString($0.id, selector: kAudioDevicePropertyDeviceUID) == uid
        }?.id
    }

    private func box(withUID uid: String) -> AudioObjectID? {
        object(withUID: uid, selector: kAudioHardwarePropertyTranslateUIDToBox)
    }

    private func object(withUID uid: String, selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let uidRef = uid as CFString
        let status = withUnsafePointer(to: uidRef) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &objectID)
        }
        return status == noErr && objectID != kAudioObjectUnknown ? objectID : nil
    }

    private func configureProxy(boxID: AudioObjectID?, targetUID: String, targetName: String) -> Bool {
        guard let boxID else { return false }
        var identifyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyIdentify,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var configurator = Int32(getpid())
        guard AudioObjectSetPropertyData(boxID, &identifyAddress, 0, nil, UInt32(MemoryLayout<Int32>.size), &configurator) == noErr else {
            return false
        }
        guard setProxyConfiguration(boxID: boxID, action: 3, value: "deviceName=Soundbar (\(targetName))"),
              setProxyConfiguration(boxID: boxID, action: 1, value: "outputDevice=\(targetUID)") else {
            return false
        }
        return true
    }

    private func setProxyConfiguration(boxID: AudioObjectID, action: Int32, value: String) -> Bool {
        var identifyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyIdentify,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var selectedAction = -action
        guard AudioObjectSetPropertyData(boxID, &identifyAddress, 0, nil, UInt32(MemoryLayout<Int32>.size), &selectedAction) == noErr else {
            return false
        }
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var configValue: CFString? = value as CFString
        return withUnsafePointer(to: &configValue) {
            AudioObjectSetPropertyData(boxID, &nameAddress, 0, nil, UInt32(MemoryLayout<CFString?>.size), $0) == noErr
        }
    }

    private func makeDefaultOutput(_ id: AudioObjectID) -> Bool {
        if defaultOutput() == id && defaultSystemOutput() == id { return true }
        let previous = defaultOutput()
        guard setDefaultOutput(id, selector: kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        guard setDefaultOutput(id, selector: kAudioHardwarePropertyDefaultSystemOutputDevice) else {
            if previous != kAudioObjectUnknown {
                _ = setDefaultOutput(previous, selector: kAudioHardwarePropertyDefaultOutputDevice)
            }
            return false
        }
        return true
    }

    private func setDefaultOutput(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = id
        var settable = DarwinBoolean(false)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectIsPropertySettable(system, &address, &settable) == noErr, settable.boolValue else { return false }
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &mutableID) == noErr
    }

    private func deviceString(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        guard id != kAudioObjectUnknown else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let result = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        return result == noErr ? value as String? : nil
    }
}
