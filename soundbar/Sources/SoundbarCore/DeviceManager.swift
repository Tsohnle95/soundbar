import CoreAudio
import Foundation

/// Reads/controls the default output device (master row + output picker).
/// Tap-free: works without audio-capture permission.
public final class DeviceManager: Sendable {
    public init() {}

    public func defaultOutputDevice() -> AudioObjectID {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device
        )
        return status == noErr ? device : kAudioObjectUnknown
    }

    public func deviceUID(for device: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return nil }
        var cfUID: CFString?
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr -> OSStatus in
            AudioObjectGetPropertyData(device, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfUID else { return nil }
        return cfUID as String
    }

    public func deviceName(for device: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return nil }
        var cfName: CFString?
        let status = withUnsafeMutablePointer(to: &cfName) { ptr -> OSStatus in
            AudioObjectGetPropertyData(device, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfName else { return nil }
        return cfName as String
    }

    public func outputDevices() -> [AudioDeviceInfo] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let n = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: n)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let def = defaultOutputDevice()
        return ids.compactMap { id in
            guard hasOutputStreams(id),
                  let name = deviceName(for: id),
                  let uid = deviceUID(for: id) else { return nil }
            return AudioDeviceInfo(
                id: id,
                name: name,
                uid: uid,
                isDefault: id == def,
                hasSettableVolume: hasSettableVolume(id)
            )
        }
    }

    private func hasOutputStreams(_ device: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    // MARK: Master volume

    /// Reads the default output's volume. Prefers per-channel 1/2 (which the
    /// virtual output and most USB devices expose) and averages them, then
    /// falls back to the master element.
    public func masterVolume() -> Float? {
        let device = defaultOutputDevice()
        guard device != kAudioObjectUnknown else { return nil }
        var channels: [Float] = []
        for element: UInt32 in [1, 2] {
            if let v = readVolume(device, element: element) { channels.append(v) }
        }
        if channels.count == 2 {
            return min(1.0, max(0.0, channels.reduce(0, +) / 2))
        }
        if let v = readVolume(device, element: kAudioObjectPropertyElementMain) { return v }
        return channels.first
    }

    private func readVolume(_ device: AudioObjectID, element: UInt32) -> Float? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &vol) == noErr else { return nil }
        return vol
    }

    @discardableResult
    public func setMasterVolume(_ value: Float) -> Bool {
        let device = defaultOutputDevice()
        guard device != kAudioObjectUnknown else { return false }
        let v = min(1.0, max(0.0, value))

        // Prefer per-channel 1/2: this is what the virtual output uses for its
        // single "total volume" and what the macOS volume keys drive.
        var wroteAny = false
        var wroteBoth = true
        for element: UInt32 in [1, 2] {
            if writeVolume(device, element: element, value: v) {
                wroteAny = true
            } else {
                wroteBoth = false
            }
        }
        if wroteBoth { return true }
        if writeVolume(device, element: kAudioObjectPropertyElementMain, value: v) { return true }
        return wroteAny || writeVolume(device, element: 1, value: v)
    }

    private func writeVolume(_ device: AudioObjectID, element: UInt32, value: Float) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue else { return false }
        var mutable = Float32(value)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &mutable) == noErr
    }

    /// True when the default output has a settable system volume (so the master
    /// slider and the macOS volume keys actually do something).
    public func defaultOutputHasSettableVolume() -> Bool {
        let device = defaultOutputDevice()
        guard device != kAudioObjectUnknown else { return false }
        return hasSettableVolume(device)
    }

    /// True when the device exposes settable output volume on both channels 1
    /// and 2 (the shape the volume keys and `setMasterVolume` rely on).
    private func hasSettableVolume(_ device: AudioObjectID) -> Bool {
        for element: UInt32 in [1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            var settable = DarwinBoolean(false)
            guard AudioObjectHasProperty(device, &addr),
                  AudioObjectIsPropertySettable(device, &addr, &settable) == noErr,
                  settable.boolValue else { return false }
        }
        return true
    }

    /// Selects the default output device and the system-sound output device so
    /// app audio and system sounds follow the same pick. Setting the
    /// system-output slot is best effort.
    public func setDefaultOutputDevice(_ device: AudioObjectID) -> Bool {
        guard setDefault(device, selector: kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        _ = setDefault(device, selector: kAudioHardwarePropertyDefaultSystemOutputDevice)
        return true
    }

    private func setDefault(_ device: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = device
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &id
        ) == noErr
    }
}
