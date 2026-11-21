import CoreAudio
import Foundation

/// One-shot topology stats from the mixer IOProc (written on the realtime
/// thread as plain stores, read on the main thread by the 1s refresh timer).
/// Tells us whether taps actually arrive as input buffers — the difference
/// between "mixer runs but outputs zeros" and "mixer works".
public final class MixerStats: @unchecked Sendable {
    nonisolated(unsafe) public var callbacks: Int = 0
    nonisolated(unsafe) public var inBuffers: Int = -1
    nonisolated(unsafe) public var outBuffers: Int = -1
    nonisolated(unsafe) public var inChannels: Int = -1
    nonisolated(unsafe) public var outChannels: Int = -1
    /// Peak |sample| seen in tap input since the last refresh reset.
    nonisolated(unsafe) public var tapPeak: Float = 0
    /// Peak |sample| written to output since the last refresh reset.
    nonisolated(unsafe) public var outPeak: Float = 0
    public init() {}

    /// Starts a new watchdog measurement window. Peak tracking must stay live so
    /// the watchdog can tell "the app is silent" from "the tap has signal but
    /// the mixer writes nothing".
    public func resetPeaks() {
        tapPeak = 0
        outPeak = 0
    }
}

/// Realtime-safe gain cell. Single Float load/store is atomic on arm64.
/// TODO(v1): replace with Synchronization.Atomic once deployment target is macOS 15+.
public final class GainCell: @unchecked Sendable {
    nonisolated(unsafe) public var gain: Float
    nonisolated(unsafe) public var muted: Bool
    public init(gain: Float = 1.0, muted: Bool = false) {
        self.gain = gain
        self.muted = muted
    }
}

@available(macOS 14.2, *)
public enum TapFactory {
    public static func makeTap(forProcess procObj: AudioObjectID, name: String) throws -> (tapID: AudioObjectID, uid: String) {
        try makeTap(forProcesses: [procObj], name: name)
    }

    /// Creates one tap that mixdowns every process belonging to a single app.
    /// Browsers/Electron emit audio from helper processes; tapping all of the
    /// app's process objects keeps one slider for the whole app.
    public static func makeTap(forProcesses procObjs: [AudioObjectID], name: String) throws -> (tapID: AudioObjectID, uid: String) {
        guard !procObjs.isEmpty else {
            throw TapError.createFailed(kAudioHardwareBadObjectError)
        }
        let desc = CATapDescription(stereoMixdownOfProcesses: procObjs)
        let uuid = UUID()
        desc.uuid = uuid
        desc.muteBehavior = CATapMuteBehavior.mutedWhenTapped
        desc.isPrivate = true
        desc.name = name
        var tapID = AudioObjectID(kAudioObjectUnknown)
        let err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr, tapID != kAudioObjectUnknown else {
            throw TapError.createFailed(err)
        }
        // Use the HAL's own tap UID for aggregate linkage (never assume the
        // description UUID is honored verbatim — a mismatched UID would build
        // an aggregate with no tap input: taps muted, mixer outputs zeros).
        let uid = tapUID(for: tapID) ?? uuid.uuidString
        return (tapID, uid)
    }

    /// Reads back the HAL-assigned UID of a tap object.
    public static func tapUID(for tapID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(tapID, &addr, 0, nil, &size) == noErr else { return nil }
        var cfUID: CFString?
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr -> OSStatus in
            AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfUID else { return nil }
        return cfUID as String
    }

    public static func destroyTap(_ tapID: AudioObjectID) {
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
    }

    /// Creates the ONE shared mixer aggregate: all tap UUIDs as input streams +
    /// the real output device as the output sub-device. A single IOProc on this
    /// aggregate applies per-tap gain and sums to the output.
    /// Per-app aggregates (each embedding the same output device) cannot work:
    /// every aggregate tries to drive the same hardware and overwrites the
    /// others' buffers — the "only the 2nd source, everything else muted" glitch.
    ///
    /// TapAutoStart is OFF: we start explicitly. With autostart on, AudioDeviceStart
    /// waits for the first tapped audio, which can stall the calling thread.
    public static func makeMixerAggregate(outputUID: String, tapUIDs: [String]) throws -> AudioObjectID {
        // Fresh UID per build: never collides with a stale aggregate left behind
        // by a previous crash (which would fail with OSStatus 1852797029).
        let uid = "Soundbar-mixer-\(UUID().uuidString)"
        let taps: [[String: Any]] = tapUIDs.map { tapUID in [
            kAudioSubTapUIDKey: tapUID,
            kAudioSubTapDriftCompensationKey: true
        ] }
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: uid,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceTapListKey: taps,
            kAudioAggregateDeviceSubDeviceListKey: [[
                kAudioSubDeviceUIDKey: outputUID
            ]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        let err = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggID)
        guard err == noErr, aggID != kAudioObjectUnknown else {
            throw TapError.aggregateFailed(err)
        }
        // Aggregate may not be ready immediately — poll briefly.
        // Short cap: this runs on the main thread, never block it long.
        for _ in 0..<10 {
            if isAlive(aggID) { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return aggID
    }

    public static func destroyAggregate(_ aggID: AudioObjectID) {
        if aggID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyAggregateDevice(aggID)
        }
    }

    private static func isAlive(_ device: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &alive) == noErr && alive != 0
    }

    /// Starts the ONE mixer IOProc on the shared aggregate. Input buffers are the
    /// tap streams (one buffer per tap, in tap-list order); output buffers drive
    /// the real output device. Applies each tap's gain and SUMS into the output.
    /// Summing (not overwriting) is the entire fix for "only one source audible".
    /// Caller must keep `cells` alive for the lifetime of the proc. `stats` is
    /// optional one-shot topology reporting for diagnostics (may be nil).
    public static func startMixerIO(
        on aggregate: AudioObjectID,
        cells: [GainCell],
        stats: MixerStats? = nil
    ) throws -> AudioDeviceIOProcID {
        let captured = cells
        var procID: AudioDeviceIOProcID?
        // NOTE: realtime context — no locks, no allocation, no Swift ARC traffic.
        let err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil) { _, inInput, _, outOutput, _ in
            let inABL = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let outABL = UnsafeMutableAudioBufferListPointer(outOutput)
            if let st = stats, st.callbacks < 200 {
                st.callbacks += 1
                if st.inBuffers < 0 {
                    st.inBuffers = inABL.count
                    st.outBuffers = outABL.count
                    st.inChannels = inABL.first.map { Int($0.mNumberChannels) } ?? -2
                    st.outChannels = outABL.first.map { Int($0.mNumberChannels) } ?? -2
                }
            }
            // Peaks stay live for the watchdog; the callback/buffer topology
            // snapshot is the only part that settles after 200 callbacks.
            let recordStats = stats != nil
            // Taps are the trailing input buffers (any hardware input streams
            // from the sub-device come first). Map tap i -> buffer offset+i.
            let tapCount = captured.count
            let offset = max(0, inABL.count - tapCount)
            // Zero outputs first (header says they arrive zeroed; be explicit
            // since we sum multiple taps into them).
            for o in 0..<outABL.count {
                let dst = outABL[o]
                guard let d = dst.mData else { continue }
                let bytes = Int(dst.mDataByteSize)
                guard bytes > 0 else { continue }
                memset(d, 0, bytes)
                outABL[o] = dst
            }
            for t in 0..<tapCount {
                let cell = captured[t]
                if cell.muted { continue }
                let g = cell.gain
                if g <= 0 { continue }
                let srcIdx = offset + t
                guard srcIdx < inABL.count else { continue }
                let src = inABL[srcIdx]
                guard let s = src.mData else { continue }
                let srcChans = max(1, Int(src.mNumberChannels))
                let srcBytes = Int(src.mDataByteSize)
                guard srcBytes > 0 else { continue }
                let sp = s.assumingMemoryBound(to: Float.self)
                if recordStats, let st = stats {
                    // Peak of the first few samples — cheap presence check.
                    let frames = srcBytes / MemoryLayout<Float>.size
                    let probe = min(max(1, frames), 64)
                    var p: Float = 0
                    for n in 0..<probe {
                        let a = sp[n] >= 0 ? sp[n] : -sp[n]
                        if a > p { p = a }
                    }
                    if p > st.tapPeak { st.tapPeak = p }
                }
                // Sum into every output buffer (single-stream devices have one;
                // this also covers split-stream hardware).
                for b in 0..<outABL.count {
                    var dst = outABL[b]
                    guard let d = dst.mData else { continue }
                    let dstChans = max(1, Int(dst.mNumberChannels))
                    let dstBytes = Int(dst.mDataByteSize)
                    guard dstBytes > 0 else { continue }
                    let chans = min(srcChans, dstChans)
                    let frames = min(srcBytes, dstBytes) / MemoryLayout<Float>.size / chans
                    guard frames > 0 else { continue }
                    let dp = d.assumingMemoryBound(to: Float.self)
                    let total = frames * chans
                    if g == 1.0 {
                        for n in 0..<total { dp[n] += sp[n] }
                    } else {
                        for n in 0..<total { dp[n] += sp[n] * g }
                    }
                    outABL[b] = dst
                }
            }
            // Final clamp to [-1, 1] after summing all taps.
            for o in 0..<outABL.count {
                let dst = outABL[o]
                guard let d = dst.mData else { continue }
                let bytes = Int(dst.mDataByteSize)
                guard bytes > 0 else { continue }
                let total = bytes / MemoryLayout<Float>.size
                guard total > 0 else { continue }
                let dp = d.assumingMemoryBound(to: Float.self)
                for n in 0..<total {
                    let v = dp[n]
                    if v > 1.0 { dp[n] = 1.0 } else if v < -1.0 { dp[n] = -1.0 }
                }
                if recordStats, let st = stats {
                    // Probe the same leading samples as the input peak so a
                    // non-zero tap probe always has a matching output probe.
                    let probe = min(total, 64)
                    var peak: Float = 0
                    for n in 0..<probe {
                        let a = dp[n] >= 0 ? dp[n] : -dp[n]
                        if a > peak { peak = a }
                    }
                    if peak > st.outPeak { st.outPeak = peak }
                }
                outABL[o] = dst
            }
        }
        guard err == noErr, let procID else {
            throw TapError.ioProcFailed(err)
        }
        let startErr = AudioDeviceStart(aggregate, procID)
        guard startErr == noErr else {
            _ = AudioDeviceDestroyIOProcID(aggregate, procID)
            throw TapError.startFailed(startErr)
        }
        return procID
    }

    public static func stopIO(on aggregate: AudioObjectID, proc: AudioDeviceIOProcID) {
        _ = AudioDeviceStop(aggregate, proc)
        _ = AudioDeviceDestroyIOProcID(aggregate, proc)
    }
}

public enum TapError: Error, Sendable, CustomStringConvertible {
    case unsupportedOS
    case noProcessObject(pid_t)
    case noOutputUID
    case createFailed(OSStatus)
    case aggregateFailed(OSStatus)
    case ioProcFailed(OSStatus)
    case startFailed(OSStatus)
    case permissionDenied(OSStatus)

    public var description: String {
        switch self {
        case .unsupportedOS: return "Requires macOS 14.2+."
        case .noProcessObject(let pid): return "No HAL process object for pid \(pid)."
        case .noOutputUID: return "Cannot resolve default output UID."
        case .createFailed(let e): return describe(e, what: "AudioHardwareCreateProcessTap")
        case .aggregateFailed(let e): return describe(e, what: "AudioHardwareCreateAggregateDevice")
        case .ioProcFailed(let e): return describe(e, what: "AudioDeviceCreateIOProcID")
        case .startFailed(let e): return describe(e, what: "AudioDeviceStart")
        case .permissionDenied(let e): return "System Audio permission denied (\(e)). Enable in Settings > Privacy & Security > Screen & System Audio Recording."
        }
    }

    private func describe(_ e: OSStatus, what: String) -> String {
        if e == kAudioHardwareIllegalOperationError || e == kAudioHardwareBadObjectError {
            return "System Audio permission denied (\(e)). Enable in Settings > Privacy & Security > Screen & System Audio Recording. (\(what))"
        }
        return "\(what) failed: OSStatus \(e)"
    }
}
