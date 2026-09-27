import CoreAudio
import Foundation

/// Phase 3: real per-app gain via process taps + ONE shared mixer aggregate.
///
/// Architecture (this is the fix for "dragging one slider mutes everything"):
/// each adjusted app gets its own CATapDescription (mutedWhenTapped, private),
/// but ALL taps feed a SINGLE aggregate device alongside the real output
/// device, with ONE IOProc that sums tap* gain into the output.
///
/// The old design built one aggregate per app, each embedding the same output
/// device with its own IOProc. N aggregates driving the same hardware fight
/// over the output buffers — each overwrites the others, so only one source
/// is audible at a time (and moving a slider can silence everything).
///
/// macOS 14.2+. Falls back to detector behavior when taps unavailable
/// (permission denial, old OS).
@MainActor
public final class TapEngine: AudioEngine {
    public private(set) var apps: [AppAudioInfo] = []
    public private(set) var devices: [AudioDeviceInfo] = []
    public private(set) var masterVolume: Float = 1.0
    public private(set) var tapError: String? = nil
    public var onChange: (() -> Void)?

    private let detector = ProcessDetector()
    private let devicesMgr = DeviceManager()
    private let store = PersistenceStore()
    private var timer: Timer?

    // One tap object per adjusted app (pid -> tap). Gain cells are shared with
    // the mixer IOProc, so slider moves apply live without rebuilding.
    // tapUID is the HAL-assigned UID read back from the tap object — this is
    // what goes into the aggregate, never the description UUID.
    private struct AppTap {
        var tapID: AudioObjectID
        var tapUID: String
        var cell: GainCell
        var bundleID: String?
    }
    private var appTaps: [pid_t: AppTap] = [:]

    // The single shared mixer: aggregate + IOProc over all current taps.
    private var mixerAggregate: AudioObjectID = kAudioObjectUnknown
    private var mixerProc: AudioDeviceIOProcID?
    private var mixerOutputUID: String?
    /// PIDs in tap-list order (input buffer i <-> mixerOrder[i]).
    private var mixerOrder: [pid_t] = []
    /// Realtime topology/signal stats from the running mixer (diagnostics).
    private let mixerStats = MixerStats()
    /// consecutive refreshes with tapPeak == 0 despite running taps (fail-safe).
    private var silentMixerTicks = 0

    public init() {}

    public func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // TODO: AudioObjectAddPropertyListener for kAudioHardwarePropertyDefaultOutputDevice
        // to rebuild taps instantly on headphone plug/unplug instead of 1s poll.
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        teardownMixer()
        teardownAllAppTaps()
    }

    public func refresh() {
        var rows = detector.soundingApps { _ in nil }
        for i in rows.indices {
            let pid = rows[i].pid
            let bid = rows[i].bundleID
            if let t = appTaps[pid] {
                rows[i].volume = t.cell.gain
                rows[i].isMuted = t.cell.muted
            } else if let s = store.savedVolume(for: bid) {
                rows[i].volume = s
            }
            if appTaps[pid] == nil, let s = store.savedMute(for: bid) {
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
        onChange?()
    }

    // MARK: - Controls

    public func setVolume(_ volume: Float, for pid: pid_t) {
        let v = min(2.0, max(0.0, volume))
        if appTaps[pid] == nil {
            ensureAppTap(for: pid)
        }
        appTaps[pid]?.cell.gain = v
        rebuildMixerIfNeeded()
        if let i = apps.firstIndex(where: { $0.pid == pid }) {
            apps[i].volume = v
            store.saveVolume(v, for: apps[i].bundleID)
        }
        onChange?()
    }

    public func setMuted(_ muted: Bool, for pid: pid_t) {
        if appTaps[pid] == nil {
            ensureAppTap(for: pid)
        }
        appTaps[pid]?.cell.muted = muted
        rebuildMixerIfNeeded()
        if let i = apps.firstIndex(where: { $0.pid == pid }) {
            apps[i].isMuted = muted
            store.saveMute(muted, for: apps[i].bundleID)
        }
        onChange?()
    }

    public func setMasterVolume(_ volume: Float) {
        let v = min(1.0, max(0.0, volume))
        if devicesMgr.setMasterVolume(v) { masterVolume = v }
        onChange?()
    }

    public func selectOutputDevice(_ device: AudioDeviceInfo) {
        if devicesMgr.setDefaultOutputDevice(device.id) {
            // Output changed -> mixer aggregate references the old UID. Rebuild.
            rebuildMixer(force: true)
            refresh()
        }
    }

    // MARK: - Tap lifecycle

    /// Drops taps for dead processes, lazily creates taps for apps needing
    /// non-default gain, then rebuilds the shared mixer if membership changed.
    private func reconcileTaps() {
        guard #available(macOS 14.2, *) else {
            tapError = TapError.unsupportedOS.description
            return
        }
        let live = Set(apps.map { $0.pid })
        // Teardown dead.
        for pid in Array(appTaps.keys) where !live.contains(pid) {
            teardownAppTap(pid: pid)
        }
        // Lazily create taps only for apps that need non-default gain.
        // (Keeps the recording indicator off when everything is at 100%.)
        var membershipChanged = false
        for row in apps where appTaps[row.pid] == nil {
            let needsTap = row.volume != 1.0 || row.isMuted
            if needsTap {
                ensureAppTap(for: row.pid)
                membershipChanged = true
            }
        }
        // Rebuild mixer if taps appeared/disappeared, output changed, or dead.
        rebuildMixerIfNeeded(extraChange: membershipChanged)
    }

    /// Creates the per-app tap object (NOT an aggregate — just the tap).
    private func ensureAppTap(for pid: pid_t) {
        guard #available(macOS 14.2, *) else { return }
        if appTaps[pid] != nil { return }
        guard let procObj = detector.processObjectID(forPID: pid) else {
            tapError = TapError.noProcessObject(pid).description
            return
        }
        let row = apps.first(where: { $0.pid == pid })
        let cell = GainCell(gain: row?.volume ?? 1.0, muted: row?.isMuted ?? false)
        do {
            let (tapID, tapUID) = try TapFactory.makeTap(forProcess: procObj, name: row?.appName ?? "pid \(pid)")
            appTaps[pid] = AppTap(tapID: tapID, tapUID: tapUID, cell: cell, bundleID: row?.bundleID)
            tapError = nil
        } catch let e as TapError {
            tapError = e.description
        } catch {
            tapError = error.localizedDescription
        }
    }

    private func teardownAppTap(pid: pid_t) {
        guard let t = appTaps.removeValue(forKey: pid) else { return }
        if #available(macOS 14.2, *) {
            TapFactory.destroyTap(t.tapID)
        }
    }

    private func teardownAllAppTaps() {
        for pid in Array(appTaps.keys) { teardownAppTap(pid: pid) }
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
            mixerOrder = []
            mixerOutputUID = nil
            return
        }
        guard let outputUID = devicesMgr.deviceUID(for: devicesMgr.defaultOutputDevice()) else {
            tapError = TapError.noOutputUID.description
            return
        }
        let uids = order.compactMap { appTaps[$0]?.tapUID }
        let cells = order.compactMap { appTaps[$0]?.cell }
        guard uids.count == order.count, cells.count == order.count else { return }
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
        } catch let e as TapError {
            tapError = e.description
        } catch {
            tapError = error.localizedDescription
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

    /// Fail-safe watchdog: if the mixer IOProc is running but reports zero tap
    /// input signal for several seconds, the aggregate linkage is broken (tap
    /// UIDs didn't resolve). Tear everything down so tapped apps un-mute and
    /// play normally instead of being trapped in silence. Runs on the 1s timer.
    private func watchdogMixer() {
        guard mixerAggregate != kAudioObjectUnknown, mixerProc != nil else {
            silentMixerTicks = 0
            return
        }
        guard mixerStats.callbacks > 30 else { return } // let IO settle
        // Only judge while some tapped app is expected to make sound.
        let livePids = Set(apps.map { $0.pid })
        let anyLive = mixerOrder.contains { livePids.contains($0) }
        guard anyLive else { return }
        let tappedMuted = mixerOrder.allSatisfy { appTaps[$0]?.cell.muted == true }
        guard !tappedMuted else {
            silentMixerTicks = 0
            return
        }
        if mixerStats.tapPeak <= 0 {
            silentMixerTicks += 1
        } else {
            silentMixerTicks = 0
            return
        }
        if silentMixerTicks == 3 {
            tapError = "Mixer got no tap audio (in=\(mixerStats.inBuffers) bufs, out=\(mixerStats.outBuffers) bufs) — taps released so apps play normally."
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
        }
    }
}
