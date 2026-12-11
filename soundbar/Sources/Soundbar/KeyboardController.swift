import AppKit
import ApplicationServices
import Foundation
import SoundbarCore

/// Drives total volume from the keyboard's volume keys and the Corsair wheel.
///
/// Ported from Sound Scroller's `ScrollerController` input fan-in: media keys
/// and raw HID reports are deduplicated, and when the output has a settable
/// system volume the native key is replayed so macOS keeps drawing its HUD.
@MainActor
final class KeyboardController: ObservableObject {
    private enum InputSource: Equatable {
        case mediaKey
        case hidWheel
    }

    private let devicesMgr = DeviceManager()
    private let keys = MediaKeys()
    private let corsairWheel = CorsairWheel()
    private let coreHIDWheel = CoreHIDWheel()

    @Published private(set) var inputReady = false
    @Published private(set) var accessibilityReady = false
    @Published private(set) var usesSystemVolume = true
    /// Only set when keyboard volume control is unavailable or needs the
    /// user's attention. nil means "nothing to report"; the panel stays quiet.
    @Published private(set) var status: String?

    /// Input Monitoring is only needed when the selected output has no system
    /// volume for macOS to change. With a settable output the volume keys work
    /// on their own, so asking for the permission would be noise.
    var needsInputMonitoring: Bool { !usesSystemVolume && !inputReady }

    private weak var engine: (any AudioEngine)?
    private var timer: Timer?
    private var previousVolume: Float = 0.5
    private var lastPermissionCheck = Date.distantPast
    private var lastInput: (key: MediaKeys.Key, source: InputSource, time: TimeInterval)?
    private var lastNativeSystemKey: (key: MediaKeys.Key, time: TimeInterval)?
    private var pendingNativeHIDKeys: [MediaKeys.Key] = []
    private var nativeHIDFlush: Task<Void, Never>?
    private var wheelStatus: WheelStatus = .idle

    private let nativeHIDCoalescingDelay = Duration.milliseconds(120)
    private let nativeKeyHIDMatchWindow: TimeInterval = 0.2

    init(engine: any AudioEngine) {
        self.engine = engine
        previousVolume = engine.masterVolume > 0 ? engine.masterVolume : 0.5

        let handleKey: (MediaKeys.Key, InputSource) -> Void = { [weak self] key, source in
            Task { @MainActor [weak self] in self?.handleKey(key, source: source) }
        }
        keys.onKey = { key in handleKey(key, .mediaKey) }
        corsairWheel.onKey = { key in handleKey(key, .hidWheel) }
        coreHIDWheel.onKey = { key in handleKey(key, .hidWheel) }
        corsairWheel.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in self?.applyWheelStatus(status) }
        }
        coreHIDWheel.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in self?.applyWheelStatus(status) }
        }

        refresh(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func requestKeyboardPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        _ = CGRequestListenEventAccess()
        refresh(force: true)
        // A grant that predates a rebuilt binary can look enabled in System
        // Settings while this binary still fails the code-requirement check.
        // Opening the pane lets the user toggle Soundbar off and back on, which
        // re-attaches the grant to the current build.
        if !inputReady, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Internals

    private func refresh(force: Bool = false) {
        usesSystemVolume = devicesMgr.defaultOutputHasSettableVolume()
        refreshPermissions(force: force)
        configureMediaKeyHandling()
        startInputSources()
    }

    private func refreshPermissions(force: Bool) {
        guard force || Date().timeIntervalSince(lastPermissionCheck) >= 5 else { return }
        lastPermissionCheck = Date()
        inputReady = CGPreflightListenEventAccess()
        accessibilityReady = AXIsProcessTrusted()
    }

    private func configureMediaKeyHandling() {
        keys.enabled = true
        keys.redirectsNativeVolumeEvents = usesSystemVolume
    }

    private func startInputSources() {
        let mediaReady = inputReady && keys.start()
        if #available(macOS 15, *) {
            // Both APIs see the same Corsair reports. Keep only CoreHID on
            // current systems so each wheel step is handled once.
            corsairWheel.stop()
            _ = coreHIDWheel.start()
        } else {
            coreHIDWheel.stop()
            _ = corsairWheel.start()
        }
        setStatus(mediaReady: mediaReady)
    }

    /// Only actionable problems reach the footer. A working volume path —
    /// either our event tap or macOS's own device volume — is silent; HID
    /// hot-plug churn is logged, not shown.
    private func setStatus(mediaReady: Bool) {
        if mediaReady {
            status = nil
            return
        }
        if inputReady {
            // Permission is present but the media-key tap could not start.
            status = keys.status
            return
        }
        // A settable output already gives macOS something to change; our tap is
        // only an enhancement, so there is nothing for the user to fix.
        status = usesSystemVolume ? nil : "Enable Input Monitoring for volume keys."
    }

    private func applyWheelStatus(_ newStatus: WheelStatus) {
        guard newStatus != wheelStatus else { return }
        wheelStatus = newStatus
        switch newStatus {
        case .ready:
            DiagLog.log("wheel: ready")
        case .noControls:
            DiagLog.log("wheel: no volume controls on the matched device")
        case .unavailable(let message):
            DiagLog.log("wheel: unavailable: \(message)")
        case .disconnected:
            DiagLog.log("wheel: disconnected")
        case .idle:
            DiagLog.log("wheel: no matching device")
        }
    }

    private func handleKey(_ key: MediaKeys.Key, source: InputSource) {
        let now = ProcessInfo.processInfo.systemUptime

        if usesSystemVolume {
            switch source {
            case .mediaKey:
                // macOS already applied the native key; note it so a matching
                // HID report is not applied twice.
                lastNativeSystemKey = (key, now)
                if let index = pendingNativeHIDKeys.firstIndex(of: key) {
                    pendingNativeHIDKeys.remove(at: index)
                }
            case .hidWheel:
                if let lastNativeSystemKey,
                   lastNativeSystemKey.key == key,
                   now - lastNativeSystemKey.time < nativeKeyHIDMatchWindow {
                    return
                }
                pendingNativeHIDKeys.append(key)
                scheduleNativeHIDFlush()
            }
            return
        }

        if let previous = lastInput,
           previous.key == key,
           previous.source != source,
           now - previous.time < 0.12 {
            // Some Corsair controls arrive both as a system media key and a raw
            // HID report. Keep one software step.
            lastInput = (key, source, now)
            return
        }
        lastInput = (key, source, now)
        applyStep(key)
    }

    private func scheduleNativeHIDFlush() {
        guard nativeHIDFlush == nil else { return }
        let delay = nativeHIDCoalescingDelay
        nativeHIDFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            let pending = self.pendingNativeHIDKeys
            self.pendingNativeHIDKeys.removeAll()
            self.nativeHIDFlush = nil
            for key in pending where !self.keys.postSystemVolumeKey(key) {
                self.applyStep(key)
            }
        }
    }

    private func applyStep(_ key: MediaKeys.Key) {
        guard let engine else { return }
        switch key {
        case .up:
            engine.setMasterVolume(Volume.step(engine.masterVolume, direction: 1))
        case .down:
            engine.setMasterVolume(Volume.step(engine.masterVolume, direction: -1))
        case .mute:
            toggleMute()
        }
        if engine.masterVolume > 0 { previousVolume = engine.masterVolume }
    }

    private func toggleMute() {
        guard let engine else { return }
        if engine.masterVolume > 0 {
            previousVolume = engine.masterVolume
            engine.setMasterVolume(0)
        } else {
            engine.setMasterVolume(previousVolume)
        }
    }
}
