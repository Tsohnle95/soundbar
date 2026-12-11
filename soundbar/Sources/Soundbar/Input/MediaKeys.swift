import AppKit
import ApplicationServices

/// Captures volume keys (including a keyboard's volume wheel) before macOS
/// sends them to the USB device's unwritable hardware volume control.
final class MediaKeys {
    enum Key: Hashable { case up, down, mute }
    var onKey: ((Key) -> Void)?
    private(set) var status = "Media keys are not ready."
    var enabled = false
    /// True once the event tap or the passive fallback monitor is installed.
    var isRunning: Bool { tap != nil || globalMonitor != nil }
    var redirectsNativeVolumeEvents = false {
        didSet { updateStatus() }
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var globalMonitor: Any?
    private var lastStartAttempt = Date.distantPast
    private var redirectedNativeKeys = Set<Key>()

    private let replayMarker: Int64 = 0x53435343524F4C4C // "SCSCROLL"

    func start() -> Bool {
        guard tap == nil, globalMonitor == nil else { return true }
        guard Date().timeIntervalSince(lastStartAttempt) >= 5 else { return false }
        lastStartAttempt = Date()
        guard CGPreflightListenEventAccess() else {
            status = "Enable Input Monitoring for media keys."
            return false
        }
        let mask = CGEventMask(1) << 14 // NX_SYSDEFINED
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: mediaKeyCallback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // Keep a passive fallback for systems that reject the active tap.
            // It can observe events, but cannot move the native popup.
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
                guard let self, self.enabled else { return }
                _ = self.handleMediaEvent(event)
            }
            status = globalMonitor == nil
                ? "Media key monitoring is unavailable."
                : "Media keys observed; macOS controls popup placement."
            return globalMonitor != nil
        }
        tap = port
        let runSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        updateStatus()
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
        redirectedNativeKeys.removeAll()
        status = "Media keys are not ready."
    }

    @discardableResult
    func postSystemVolumeKey(_ key: Key) -> Bool {
        let keyCode: Int
        switch key {
        case .up: keyCode = 0
        case .down: keyCode = 1
        case .mute: keyCode = 7
        }
        let keyDown = (keyCode << 16) | (0x0a << 8)
        let keyUp = (keyCode << 16) | (0x0b << 8)
        let timestamp = ProcessInfo.processInfo.systemUptime
        // NSScreen.screens.first is the display with the menu bar. Supply its
        // center as the replay location; macOS still controls where the native
        // HUD appears and, on the tested setup, followed the focused display.
        let primaryScreen = NSScreen.screens.first
        let screenNumber = primaryScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let primaryDisplayID = screenNumber.map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
        let primaryBounds = CGDisplayBounds(primaryDisplayID)
        let eventLocation = CGPoint(x: primaryBounds.midX, y: primaryBounds.midY)
        let down = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: keyDown,
            data2: -1
        )?.cgEvent
        let up = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: keyUp,
            data2: -1
        )?.cgEvent
        guard let down, let up else { return false }
        down.location = eventLocation
        up.location = eventLocation
        down.setIntegerValueField(.eventSourceUserData, value: replayMarker)
        up.setIntegerValueField(.eventSourceUserData, value: replayMarker)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    fileprivate func handle(_ event: CGEvent, type: CGEventType) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            redirectedNativeKeys.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard enabled, type.rawValue == 14,
              event.getIntegerValueField(.eventSourceUserData) != replayMarker,
              let nsEvent = NSEvent(cgEvent: event),
              let (key, state) = decodedMediaKey(nsEvent) else {
            return Unmanaged.passUnretained(event)
        }

        if state == 0x0a { onKey?(key) } // key down
        guard redirectsNativeVolumeEvents else { return Unmanaged.passUnretained(event) }

        if state == 0x0a {
            guard postSystemVolumeKey(key) else { return Unmanaged.passUnretained(event) }
            redirectedNativeKeys.insert(key)
            return nil
        }
        if state == 0x0b, redirectedNativeKeys.remove(key) != nil {
            return nil // consume the original key-up paired with our replay
        }
        return Unmanaged.passUnretained(event)
    }

    @discardableResult
    private func handleMediaEvent(_ nsEvent: NSEvent) -> Bool {
        guard let (key, state) = decodedMediaKey(nsEvent) else { return false }
        if state == 0x0a { onKey?(key) } // key down; the key-up event remains untouched
        return true
    }

    private func decodedMediaKey(_ nsEvent: NSEvent) -> (Key, Int)? {
        guard nsEvent.subtype.rawValue == 8 else { return nil }
        let code = (nsEvent.data1 >> 16) & 0xffff
        let state = (nsEvent.data1 >> 8) & 0xff
        let key: Key
        switch code {
        case 0: key = .up
        case 1: key = .down
        case 7: key = .mute
        default: return nil
        }
        return (key, state)
    }

    private func updateStatus() {
        guard tap != nil else { return }
        status = redirectsNativeVolumeEvents
            ? "Native volume keys are replayed on the primary display."
            : "Media keys observed; native events pass through."
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MediaKeys>.fromOpaque(userInfo).takeUnretainedValue().handle(event, type: type)
}
