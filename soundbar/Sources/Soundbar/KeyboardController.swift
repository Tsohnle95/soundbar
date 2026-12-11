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
    @Published private(set) var status = "Keyboard volume is not connected."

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
        // Ask MediaKeys first even when Input Monitoring is missing; that call
        // sets the actionable "Enable Input Monitoring…" status text.
        let mediaReady = keys.start() && inputReady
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

    /// The footer reports only actionable state: whether volume keys work, and
    /// when they do not, whether the dedicated wheel can stand in. Hot-plug
    /// churn (device removed, seized, re-enumerated) is logged rather than
    /// shown, so a transient HID event cannot leave a message behind.
    private func setStatus(mediaReady: Bool) {
        if mediaReady {
            // Media keys cover the volume keys and, on this hardware, the
            // wheel too (the K95 sends ordinary system volume keys).
            status = "Volume keys active."
            return
        }
        if inputReady {
            status = wheelStatus == .ready
                ? "Corsair wheel active; media keys are not ready."
                : keys.status
            return
        }
        if usesSystemVolume {
            // macOS changes the device volume itself; the event tap would only
            // add our own HUD replay.
            status = "Volume keys work natively."
            return
        }
        status = wheelStatus == .ready
            ? "Corsair wheel active. Volume keys need Input Monitoring."
            : "Enable Input Monitoring for volume keys."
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
        setStatus(mediaReady: inputReady && keys.isRunning)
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
