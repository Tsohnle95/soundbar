import CoreAudio
import Foundation

/// Real per-app gain via process taps + ONE shared mixer aggregate, plus total
/// volume via the virtual output.
///
/// Architecture:
/// each adjusted app gets ONE CATapDescription covering every HAL process that
/// belongs to it (`mutedWhenTapped`, private), and ALL taps feed a SINGLE
/// aggregate device alongside the real output device, with ONE IOProc that sums
/// tap* gain into the output. One tap per app (not per pid) is what makes
/// browsers and Electron apps controllable from a single slider.
///
/// Total volume is the default output device's system volume. When the Proxy
/// Audio Device from Sound Scroller is installed it is selected as the default
/// output, which gives the whole system a real, settable volume stage.
///
/// macOS 14.2+. Falls back to detector behavior when taps are unavailable
/// (permission denial, old OS).
@MainActor
public final class TapEngine: AudioEngine {
    public private(set) var apps: [AppAudioInfo] = []
    public private(set) var devices: [AudioDeviceInfo] = []
    public private(set) var masterVolume: Float = 1.0
    public private(set) var tapError: String? = nil
    public var audioSupportInstalled: Bool { proxyOutput.isInstalled }
    public var onChange: (() -> Void)?

    private let detector = ProcessDetector()
    private let devicesMgr = DeviceManager()
    private let proxyOutput = ProxyOutput()
    private let store = PersistenceStore()
    private var timer: Timer?
    private var didConfigureProxy = false

    // One tap object per adjusted app (key -> tap). Gain cells are shared with
    // the mixer IOProc, so slider moves apply live without rebuilding.
    // tapUID is the HAL-assigned UID read back from the tap object — this is
    // what goes into the aggregate, never the description UUID.
    private struct AppTap {
        var tapID: AudioObjectID
        var tapUID: String
        var cell: GainCell
        var bundleID: String?
        /// Process objects the tap was built from (to detect membership change).
        var pids: [pid_t]
    }
    private var appTaps: [String: AppTap] = [:]

    // The single shared mixer: aggregate + IOProc over all current taps.
    private var mixerAggregate: AudioObjectID = kAudioObjectUnknown
    private var mixerProc: AudioDeviceIOProcID?
    private var mixerOutputUID: String?
    /// App keys in tap-list order (input buffer i <-> mixerOrder[i]).
    private var mixerOrder: [String] = []
    /// Realtime topology/signal stats from the running mixer (diagnostics).
    private let mixerStats = MixerStats()
    /// consecutive refreshes with tapPeak == 0 despite running taps (fail-safe).
    private var silentMixerTicks = 0

    public init() {}

    public func start() {
        DiagLog.begin("TapEngine.start")
        DiagLog.log("start: output=\(devicesMgr.deviceName(for: devicesMgr.defaultOutputDevice()) ?? "-") uid=\(devicesMgr.deviceUID(for: devicesMgr.defaultOutputDevice()) ?? "-")")
        if !didConfigureProxy {
            didConfigureProxy = true
            if let err = proxyOutput.ensureConfigured() {
                tapError = err
                DiagLog.log("proxy ensureConfigured FAIL \(err)")
            } else {
                DiagLog.log("proxy ensureConfigured ok installed=\(proxyOutput.isInstalled)")
            }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // TODO: AudioObjectAddPropertyListener for kAudioHardwarePropertyDefaultOutputDevice
        // to rebuild taps instantly on headphone plug/unplug instead of 1s poll.
    }

    public func stop() {
        DiagLog.log("stop")
        timer?.invalidate()
        timer = nil
        teardownMixer()
        teardownAllAppTaps()
    }

    public func refresh() {
        var rows = detector.soundingApps()
        for i in rows.indices {
            let key = rows[i].key
            let bid = rows[i].bundleID
            if let t = appTaps[key] {
                rows[i].volume = t.cell.gain
                rows[i].isMuted = t.cell.muted
            } else if let s = store.savedVolume(for: bid) {
                rows[i].volume = s
            }
            if appTaps[key] == nil, let s = store.savedMute(for: bid) {
                rows[i].isMuted = s
            }
        }
        let hidden = store.hiddenBundleIDs
        if !hidden.isEmpty {
            rows.removeAll { $0.bundleID.map { hidden.contains($0) } ?? false }
        }
        self.apps = rows
        self.devices = devicesMgr.outputDevices()
        if let mv = devicesMgr.masterVolume() { self.masterVolume = mv }
        reconcileTaps()
        watchdogMixer()
        DiagLog.log("refresh master=\(String(format: "%.3f", masterVolume)) apps=[\(rows.map { "\($0.key):\($0.appName):pids\($0.pids):\(String(format: "%.2f", $0.volume))\($0.isMuted ? "M" : "")" }.joined(separator: ","))] taps=\(appTaps.count) agg=\(mixerAggregate) cb=\(mixerStats.callbacks) in=\(mixerStats.inBuffers) out=\(mixerStats.outBuffers) tapPeak=\(String(format: "%.4f", mixerStats.tapPeak)) outPeak=\(String(format: "%.4f", mixerStats.outPeak)) err=\(tapError ?? "-")")
        // Peaks cover the second that just elapsed; start a fresh window so the
        // watchdog can never act on stale signal from an earlier second.
        mixerStats.resetPeaks()
        onChange?()
    }

    // MARK: - Controls

    public func setVolume(_ volume: Float, for key: String) {
        let v = min(GainMath.maxGain, max(0.0, volume))
        DiagLog.log("setVolume key=\(key) -> \(String(format: "%.3f", v)) hasTap=\(appTaps[key] != nil)")
        if appTaps[key] == nil, let app = apps.first(where: { $0.key == key }) {
            ensureAppTap(for: app)
        }
        appTaps[key]?.cell.gain = v
        rebuildMixerIfNeeded()
        if let i = apps.firstIndex(where: { $0.key == key }) {
            apps[i].volume = v
            store.saveVolume(v, for: apps[i].bundleID)
        }
        onChange?()
    }

    public func setMuted(_ muted: Bool, for key: String) {
        DiagLog.log("setMuted key=\(key) -> \(muted) hasTap=\(appTaps[key] != nil)")
        if appTaps[key] == nil, let app = apps.first(where: { $0.key == key }) {
            ensureAppTap(for: app)
        }
        appTaps[key]?.cell.muted = muted
        rebuildMixerIfNeeded()
        if let i = apps.firstIndex(where: { $0.key == key }) {
            apps[i].isMuted = muted
            store.saveMute(muted, for: apps[i].bundleID)
        }
        onChange?()
    }

    public func setMasterVolume(_ volume: Float) {
        let v = min(1.0, max(0.0, volume))
        masterVolume = v
        if !devicesMgr.setMasterVolume(v), !proxyOutput.isInstalled {
            tapError = "This output has no software volume control. Total volume needs the virtual audio device installed."
        }
        onChange?()
    }

    /// Switches the system output to the user's explicit choice. Never called
    /// automatically: the app does not re-route audio on its own, so picking
    /// the physical interface directly sticks.
    public func selectOutputDevice(_ device: AudioDeviceInfo) {
        if device.uid == ProxyOutput.deviceUID {
            // The virtual output needs its forwarding target configured before
            // it can carry audio, and it must occupy both default slots.
            if let err = proxyOutput.ensureSelected() {
                tapError = err
                DiagLog.log("selectOutputDevice proxy FAIL \(err)")
            } else {
                DiagLog.log("selectOutputDevice proxy ok")
                rebuildMixer(force: true)
                refresh()
            }
        } else if devicesMgr.setDefaultOutputDevice(device.id) {
            // Output changed -> mixer aggregate references the old UID. Rebuild.
            rebuildMixer(force: true)
            refresh()
        }
    }

    // MARK: - Tap lifecycle

    /// Drops taps for dead apps, lazily creates taps for apps needing non-default
    /// gain (or whose process set changed), then rebuilds the shared mixer.
    private func reconcileTaps() {
        guard #available(macOS 14.2, *) else {
            tapError = TapError.unsupportedOS.description
            return
        }
        let live = Set(apps.map { $0.key })
        // Teardown taps for apps that stopped sounding.
        for key in Array(appTaps.keys) where !live.contains(key) {
            teardownAppTap(key: key)
        }

        var membershipChanged = false
        for app in apps {
            let needsTap = app.volume != 1.0 || app.isMuted
            if appTaps[app.key] == nil {
                if needsTap {
                    ensureAppTap(for: app)
                    membershipChanged = true
                }
            } else if appTaps[app.key]!.pids != app.pids {
                // The app gained/lost an audio helper process: rebuild its tap.
                teardownAppTap(key: app.key)
                ensureAppTap(for: app)
                membershipChanged = true
            }
        }
        rebuildMixerIfNeeded(extraChange: membershipChanged)
    }

    /// Creates the per-app tap object (NOT an aggregate — just the tap) covering
    /// every HAL process the app is currently playing through.
    private func ensureAppTap(for app: AppAudioInfo) {
        guard #available(macOS 14.2, *) else { return }
        if appTaps[app.key] != nil { return }
        let procObjs = detector.processObjectIDs(forPIDs: app.pids)
        guard !procObjs.isEmpty else {
            tapError = TapError.noProcessObject(app.pids.first ?? 0).description
            DiagLog.log("ensureTap key=\(app.key) FAIL noProcessObject pids=\(app.pids)")
            return
        }
        let cell = GainCell(gain: app.volume, muted: app.isMuted)
        do {
            let (tapID, tapUID) = try TapFactory.makeTap(forProcesses: procObjs, name: app.appName)
            appTaps[app.key] = AppTap(tapID: tapID, tapUID: tapUID, cell: cell, bundleID: app.bundleID, pids: app.pids)
            tapError = nil
            DiagLog.log("ensureTap key=\(app.key) name=\(app.appName) OK tapID=\(tapID) procs=\(procObjs.count)")
        } catch let e as TapError {
            tapError = e.description
            DiagLog.log("ensureTap key=\(app.key) FAIL \(e.description)")
        } catch {
            tapError = error.localizedDescription
            DiagLog.log("ensureTap key=\(app.key) FAIL \(error.localizedDescription)")
        }
    }

    private func teardownAppTap(key: String) {
        guard let t = appTaps.removeValue(forKey: key) else { return }
        if #available(macOS 14.2, *) {
            TapFactory.destroyTap(t.tapID)
        }
    }

    private func teardownAllAppTaps() {
        for key in Array(appTaps.keys) { teardownAppTap(key: key) }
    }

    // MARK: - Shared mixer

    /// Rebuilds the single mixer aggregate if tap membership or output changed.
    /// Gain/mute slider moves do NOT need this — they write straight into the
    /// shared GainCells the running IOProc already reads.
    private func rebuildMixerIfNeeded(extraChange: Bool = false) {
        guard #available(macOS 14.2, *) else { return }
        let order = appTaps.keys.sorted()
        let outputUID = devicesMgr.deviceUID(for: devicesMgr.defaultOutputDevice())
        let need: Bool = extraChange
            || order != mixerOrder
            || outputUID != mixerOutputUID
            || (mixerAggregate == kAudioObjectUnknown && !order.isEmpty)
        guard need else { return }
        rebuildMixer(force: false)
    }

    private func rebuildMixer(force: Bool) {
        guard #available(macOS 14.2, *) else { return }
        _ = force
        teardownMixer()
        let order = appTaps.keys.sorted()
        guard !order.isEmpty else {
            // Nothing adjusted: no taps, no mixer, no recording indicator.
            // Remember the output so the 1s refresh does not rebuild every tick.
            mixerOrder = []
            mixerOutputUID = devicesMgr.deviceUID(for: devicesMgr.defaultOutputDevice())
            DiagLog.log("rebuildMixer: no taps -> teardown")
            return
        }
        guard let outputUID = devicesMgr.deviceUID(for: devicesMgr.defaultOutputDevice()) else {
            tapError = TapError.noOutputUID.description
            DiagLog.log("rebuildMixer FAIL noOutputUID")
            return
        }
        let uids = order.compactMap { appTaps[$0]?.tapUID }
        let cells = order.compactMap { appTaps[$0]?.cell }
        guard uids.count == order.count, cells.count == order.count else {
            DiagLog.log("rebuildMixer FAIL uid/cell mismatch order=\(order.count) uids=\(uids.count) cells=\(cells.count)")
            return
        }
        do {
            mixerStats.callbacks = 0
            mixerStats.inBuffers = -1
            mixerStats.outBuffers = -1
            mixerStats.tapPeak = 0
            mixerStats.outPeak = 0
            let aggID = try TapFactory.makeMixerAggregate(outputUID: outputUID, tapUIDs: uids)
            let proc: AudioDeviceIOProcID
            do {
                proc = try TapFactory.startMixerIO(on: aggID, cells: cells, stats: mixerStats)
            } catch {
                TapFactory.destroyAggregate(aggID)
                throw error
            }
            mixerAggregate = aggID
            mixerProc = proc
            mixerOrder = order
            mixerOutputUID = outputUID
            tapError = nil
            DiagLog.log("rebuildMixer OK order=\(order) agg=\(aggID) out=\(outputUID)")
        } catch let e as TapError {
            tapError = e.description
            DiagLog.log("rebuildMixer FAIL \(e.description)")
        } catch {
            tapError = error.localizedDescription
            DiagLog.log("rebuildMixer FAIL \(error.localizedDescription)")
        }
    }

    private func teardownMixer() {
        if #available(macOS 14.2, *) {
            if let proc = mixerProc, mixerAggregate != kAudioObjectUnknown {
                TapFactory.stopIO(on: mixerAggregate, proc: proc)
            }
            if mixerAggregate != kAudioObjectUnknown {
                TapFactory.destroyAggregate(mixerAggregate)
            }
        }
        mixerProc = nil
        mixerAggregate = kAudioObjectUnknown
        silentMixerTicks = 0
    }

    /// Fail-safe watchdog: taps use `mutedWhenTapped`, so a broken aggregate
    /// linkage would leave an adjusted app silent. Silence alone is NOT evidence
    /// of failure: a muted tap, a zero-gain slider, or an app that is simply not
    /// playing all legitimately produce no signal, and releasing the tap would
    /// make that app audible again. Fail open only when an audible tap is
    /// producing input signal while the mixer writes no output at all.
    /// Runs on the 1s timer.
    private func watchdogMixer() {
        guard mixerAggregate != kAudioObjectUnknown, mixerProc != nil else {
            silentMixerTicks = 0
            return
        }
        guard mixerStats.callbacks > 30 else { return } // let IO settle
        guard mixerStats.tapPeak > 0, mixerStats.outPeak <= 0 else {
            silentMixerTicks = 0
            return
        }
        silentMixerTicks += 1
        if silentMixerTicks == 3 {
            tapError = "Mixer received tap audio but wrote no output (in=\(mixerStats.inBuffers) bufs, out=\(mixerStats.outBuffers) bufs) — taps released so apps play normally."
            DiagLog.log("watchdog WARN signal but no output ticks=3 in=\(mixerStats.inBuffers) out=\(mixerStats.outBuffers) tapPeak=\(mixerStats.tapPeak) outPeak=\(mixerStats.outPeak) order=\(mixerOrder)")
        }
        if silentMixerTicks >= 5 {
            // Fail OPEN: destroy taps + mixer, clear persisted non-default
            // gains that would re-tap on next launch, go detector-quiet.
            teardownMixer()
            teardownAllAppTaps()
            mixerOrder = []
            mixerOutputUID = nil
            silentMixerTicks = 0
            tapError = "Tap audio path silent — released all taps so sound plays normally. Sliders will re-tap on next adjust."
            DiagLog.log("watchdog FAIL-OPEN released all taps")
        }
    }
}
