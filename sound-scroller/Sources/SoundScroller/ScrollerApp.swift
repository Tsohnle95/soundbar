import SwiftUI
import AppKit
import ApplicationServices
import os

@main
struct ScrollerApp: App {
    @StateObject private var controller = ScrollerController()

    var body: some Scene {
        WindowGroup("Sound Scroller") {
            ScrollerPanel(controller: controller)
        }
        .windowResizability(.contentSize)

        MenuBarExtra("Sound Scroller", systemImage: controller.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") {
            ScrollerPanel(controller: controller)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct ScrollerPanel: View {
    @ObservedObject var controller: ScrollerController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sound Scroller").font(.headline)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }.buttonStyle(.link)
            }
            Text(controller.outputName).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { controller.toggleMute() } label: {
                    Image(systemName: controller.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                }.buttonStyle(.plain)
                Slider(value: Binding(get: { controller.volume }, set: { controller.setVolume($0) }), in: 0...1)
                Text("\(Int((controller.volume * 100).rounded()))%")
                    .font(.caption.monospacedDigit()).frame(width: 40)
            }
            if let error = controller.error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if controller.routeStarting {
                Text("Starting audio route…")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !controller.routeRunning {
                Text("Audio route is not running.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Use your keyboard volume wheel or the slider.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !controller.keysReady || !controller.inputReady || !controller.accessibilityReady {
                Text("Keyboard access: \(controller.inputReady ? "Input Monitoring on" : "Input Monitoring needed"), \(controller.accessibilityReady ? "Device Control on" : "Device Control needed").")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Allow keyboard control") { controller.requestKeyboardPermission() }
                    .font(.caption)
            }
            Text(controller.mediaKeyStatus).font(.caption).foregroundStyle(.secondary)
            Text(controller.keyboardStatus).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 320)
    }
}

@MainActor
final class ScrollerController: ObservableObject {
    private enum InputSource: Equatable {
        case mediaKey
        case hidWheel
    }

    private let logger = Logger(subsystem: "com.soundbar.soundscroller", category: "keyboard")
    @Published private(set) var volume: Float
    @Published private(set) var outputName = "Checking output…"
    @Published private(set) var error: String?
    @Published private(set) var routeStarting = false
    @Published private(set) var routeRunning = false
    @Published private(set) var keysReady = false
    @Published private(set) var inputReady = false
    @Published private(set) var accessibilityReady = false
    @Published private(set) var mediaKeyStatus = "Media keys are not ready."
    @Published private(set) var keyboardStatus = "Waiting for keyboard device"
    private var previousVolume: Float = 0.5
    private let router = AudioRouter()
    private let keys = MediaKeys()
    private let corsairWheel = CorsairWheel()
    private let coreHIDWheel = CoreHIDWheel()
    private var timer: Timer?
    private var lastPermissionCheck = Date.distantPast
    private var lastInput: (key: MediaKeys.Key, source: InputSource, time: TimeInterval)?
    private var lastNativeSystemKey: (key: MediaKeys.Key, time: TimeInterval)?
    private var pendingNativeHIDKeys: [MediaKeys.Key] = []
    private var nativeHIDFlush: Task<Void, Never>?
    private var restoredVolumeToSystemOutput = false

    private let nativeHIDCoalescingDelay = Duration.milliseconds(120)
    private let nativeKeyHIDMatchWindow: TimeInterval = 0.2

    init() {
        let saved = UserDefaults.standard.object(forKey: "masterVolume") as? Float ?? 1
        volume = Volume.clamp(saved)
        router.gain.value = volume
        let handleKey: (MediaKeys.Key, InputSource) -> Void = { [weak self] key, source in
            Task { @MainActor [weak self] in
                self?.handleKey(key, source: source)
            }
        }
        keys.onKey = { key in handleKey(key, .mediaKey) }
        corsairWheel.onKey = { key in handleKey(key, .hidWheel) }
        coreHIDWheel.onKey = { key in handleKey(key, .hidWheel) }
        corsairWheel.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in self?.keyboardStatus = status }
        }
        coreHIDWheel.onStatus = { [weak self] status in self?.keyboardStatus = status }
        router.refresh()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func setVolume(_ value: Float) {
        volume = Volume.clamp(value)
        if volume > 0 { previousVolume = volume }
        _ = router.setVolume(volume)
        UserDefaults.standard.set(volume, forKey: "masterVolume")
    }

    func toggleMute() { setVolume(volume > 0 ? 0 : previousVolume) }

    func requestKeyboardPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        _ = CGRequestListenEventAccess()
        refreshPermissions(force: true)
        configureMediaKeyHandling()
        startInputSources()
    }

    private func refresh() {
        if let systemVolume = router.refresh() {
            if !restoredVolumeToSystemOutput {
                restoredVolumeToSystemOutput = true
                if UserDefaults.standard.object(forKey: "masterVolume") != nil {
                    _ = router.setVolume(volume)
                } else {
                    syncSystemVolume(systemVolume)
                }
            } else {
                syncSystemVolume(systemVolume)
            }
        }
        outputName = router.outputName
        error = router.error
        routeStarting = router.starting
        routeRunning = router.running
        refreshPermissions()
        configureMediaKeyHandling()
        startInputSources()
    }

    private func configureMediaKeyHandling() {
        keys.enabled = router.running || router.usesSystemVolume
        keys.redirectsNativeVolumeEvents = router.usesSystemVolume
    }

    private func syncSystemVolume(_ value: Float) {
        guard abs(volume - value) >= 0.005 else { return }
        volume = value
        if value > 0 { previousVolume = value }
        UserDefaults.standard.set(value, forKey: "masterVolume")
    }

    private func refreshPermissions(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastPermissionCheck) >= 5 else { return }
        lastPermissionCheck = Date()
        inputReady = CGPreflightListenEventAccess()
        accessibilityReady = AXIsProcessTrusted()
    }

    private func startInputSources() {
        let mediaReady = inputReady && keys.start()
        let hidReady: Bool
        if #available(macOS 15, *) {
            // Both APIs see the same Corsair reports. Keep only CoreHID on
            // current systems to avoid processing each wheel step twice.
            corsairWheel.stop()
            hidReady = coreHIDWheel.start()
        } else {
            coreHIDWheel.stop()
            hidReady = corsairWheel.start()
        }
        keysReady = mediaReady || hidReady
        mediaKeyStatus = keys.status
    }

    private func handleKey(_ key: MediaKeys.Key, source: InputSource) {
        let now = ProcessInfo.processInfo.systemUptime
        if router.usesSystemVolume {
            switch source {
            case .mediaKey:
                lastNativeSystemKey = (key, now)
                if let pendingIndex = pendingNativeHIDKeys.firstIndex(of: key) {
                    pendingNativeHIDKeys.remove(at: pendingIndex)
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self, let value = self.router.refresh() else { return }
                    self.syncSystemVolume(value)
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
            // Some Corsair controls arrive both as a system media key and a
            // raw HID report. Keep one software-volume step; macOS owns HUDs.
            lastInput = (key, source, now)
            return
        }
        lastInput = (key, source, now)

        switch key {
        case .up: setVolume(Volume.step(volume, direction: 1))
        case .down: setVolume(Volume.step(volume, direction: -1))
        case .mute: toggleMute()
        }
        logger.info("Media key handled; volume \(self.volume)")
    }

    private func scheduleNativeHIDFlush() {
        guard nativeHIDFlush == nil else { return }
        let coalescingDelay = nativeHIDCoalescingDelay
        nativeHIDFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: coalescingDelay)
            guard let self else { return }
            let pending = self.pendingNativeHIDKeys
            self.pendingNativeHIDKeys.removeAll()
            self.nativeHIDFlush = nil
            for key in pending where !self.keys.postSystemVolumeKey(key) {
                switch key {
                case .up: self.setVolume(Volume.step(self.volume, direction: 1))
                case .down: self.setVolume(Volume.step(self.volume, direction: -1))
                case .mute: self.toggleMute()
                }
            }
        }
    }
}
