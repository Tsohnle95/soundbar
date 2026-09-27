import CoreAudio
import AudioToolbox
import Foundation
import os

/// Main-actor view of the current default output and route state. Core Audio
/// route construction and start/stop calls run on a serial worker because HAL
/// can take a long time to return from AudioDeviceStart.
@MainActor
final class AudioRouter {
    private(set) var outputName = "No output"
    private(set) var error: String?
    private(set) var running = false
    private(set) var starting = false
    private(set) var usesSystemVolume = false
    private var outputID: AudioObjectID = kAudioObjectUnknown
    private var attemptedProxySetup = false
    private var proxySetupError: String?
    let gain: GainValue
    private let worker: AudioRouteWorker

    init() {
        let gain = GainValue()
        self.gain = gain
        worker = AudioRouteWorker(gain: gain)
    }

    @discardableResult
    func refresh() -> Float? {
        var current = defaultOutput()
        if !attemptedProxySetup {
            attemptedProxySetup = true
            if let proxyID = configureProxyOutputIfAvailable() {
                current = proxyID
            }
        }
        let supportsSystemVolume = hasSettableSystemVolume(current)
        if current != outputID {
            outputID = current
            outputName = deviceString(current, selector: kAudioDevicePropertyDeviceNameCFString) ?? "No output"
            usesSystemVolume = supportsSystemVolume
            worker.selectOutput(current, name: outputName, usesSystemVolume: supportsSystemVolume)
        } else if supportsSystemVolume != usesSystemVolume {
            usesSystemVolume = supportsSystemVolume
            worker.selectOutput(current, name: outputName, usesSystemVolume: supportsSystemVolume)
        } else if current != kAudioObjectUnknown {
            worker.retryIfNeeded()
        }

        if usesSystemVolume {
            running = true
            starting = false
            error = proxySetupError
            return readSystemVolume(current)
        }

        let state = worker.snapshot
        running = state.running
        starting = state.starting
        error = proxySetupError ?? state.error
        return nil
    }

    @discardableResult
    func setVolume(_ value: Float) -> Bool {
        let volume = Volume.clamp(value)
        guard usesSystemVolume else {
            gain.value = volume
            return true
        }

        for channel in [AudioObjectPropertyElement(1), 2] {
            var address = deviceVolumeAddress(channel: channel)
            var mutableVolume = volume
            let status = withUnsafePointer(to: &mutableVolume) {
                AudioObjectSetPropertyData(
                    outputID,
                    &address,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float>.size),
                    $0
                )
            }
            guard status == noErr else {
                usesSystemVolume = false
                gain.value = volume
                worker.selectOutput(outputID, name: outputName, usesSystemVolume: false)
                return false
            }
        }
        gain.value = volume
        return true
    }

    func stop() {
        outputID = kAudioObjectUnknown
        outputName = "No output"
        running = false
        starting = false
        usesSystemVolume = false
        worker.selectOutput(kAudioObjectUnknown, name: outputName)
    }

    private func defaultOutput() -> AudioObjectID {
        defaultOutput(for: kAudioHardwarePropertyDefaultOutputDevice)
    }

    private func defaultSystemOutput() -> AudioObjectID {
        defaultOutput(for: kAudioHardwarePropertyDefaultSystemOutputDevice)
    }

    private func defaultOutput(for selector: AudioObjectPropertySelector) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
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

    private func configureProxyOutputIfAvailable() -> AudioObjectID? {
        guard let proxyID = device(withUID: "ProxyAudioDevice_UID") else { return nil }

        if UserDefaults.standard.bool(forKey: "soundScrollerProxyOutputConfigured") {
            if defaultOutput() == proxyID && defaultSystemOutput() != proxyID {
                guard makeDefaultOutput(proxyID) else {
                    proxySetupError = "Could not select the Sound Scroller virtual output for system audio."
                    return nil
                }
            }
            return nil
        }

        guard
              let boxID = object(withUID: "ProxyAudioBox_UID", selector: kAudioHardwarePropertyTranslateUIDToBox),
              let physicalID = outputDevices().first(where: {
                  ($0.name?.localizedCaseInsensitiveContains("Scarlett Solo USB") ?? false)
              })?.id,
              let physicalUID = deviceString(physicalID, selector: kAudioDevicePropertyDeviceUID),
              configureProxy(boxID: boxID, targetUID: physicalUID, targetName: "Scarlett Solo USB") else {
            return nil
        }

        guard makeDefaultOutput(proxyID) else {
            proxySetupError = "Could not select the Sound Scroller virtual output as the system default."
            return nil
        }
        UserDefaults.standard.set(true, forKey: "soundScrollerProxyOutputConfigured")
        proxySetupError = nil
        return proxyID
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
        return ids.map { (id: $0, name: deviceString($0, selector: kAudioDevicePropertyDeviceNameCFString)) }
    }

    private func device(withUID uid: String) -> AudioObjectID? {
        outputDevices().first {
            deviceString($0.id, selector: kAudioDevicePropertyDeviceUID) == uid
        }?.id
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
            AudioObjectGetPropertyData(
                system,
                &address,
                UInt32(MemoryLayout<CFString>.size),
                $0,
                &size,
                &objectID
            )
        }
        return status == noErr && objectID != kAudioObjectUnknown ? objectID : nil
    }

    private func configureProxy(boxID: AudioObjectID, targetUID: String, targetName: String) -> Bool {
        var identifyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyIdentify,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var configurator = Int32(getpid())
        guard AudioObjectSetPropertyData(
            boxID,
            &identifyAddress,
            0,
            nil,
            UInt32(MemoryLayout<Int32>.size),
            &configurator
        ) == noErr else {
            proxySetupError = "Could not configure the Sound Scroller virtual output."
            return false
        }

        guard setProxyConfiguration(boxID: boxID, action: 3, value: "deviceName=Sound Scroller (\(targetName))"),
              setProxyConfiguration(boxID: boxID, action: 1, value: "outputDevice=\(targetUID)") else {
            proxySetupError = "Could not route the Sound Scroller virtual output to \(targetName)."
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
        guard AudioObjectSetPropertyData(
            boxID,
            &identifyAddress,
            0,
            nil,
            UInt32(MemoryLayout<Int32>.size),
            &selectedAction
        ) == noErr else { return false }

        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var configValue: CFString? = value as CFString
        return withUnsafePointer(to: &configValue) {
            AudioObjectSetPropertyData(
                boxID,
                &nameAddress,
                0,
                nil,
                UInt32(MemoryLayout<CFString?>.size),
                $0
            ) == noErr
        }
    }

    private func makeDefaultOutput(_ id: AudioObjectID) -> Bool {
        let previousDefault = defaultOutput()
        guard setDefaultOutput(id, selector: kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        guard setDefaultOutput(id, selector: kAudioHardwarePropertyDefaultSystemOutputDevice) else {
            if previousDefault != kAudioObjectUnknown {
                _ = setDefaultOutput(previousDefault, selector: kAudioHardwarePropertyDefaultOutputDevice)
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
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectIsPropertySettable(systemObject, &address, &settable) == noErr,
              settable.boolValue else { return false }
        return AudioObjectSetPropertyData(
            systemObject,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &mutableID
        ) == noErr
    }

    private func deviceVolumeAddress(channel: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )
    }

    private func hasSettableSystemVolume(_ id: AudioObjectID) -> Bool {
        guard id != kAudioObjectUnknown else { return false }
        return [AudioObjectPropertyElement(1), 2].allSatisfy { channel in
            var address = deviceVolumeAddress(channel: channel)
            var settable = DarwinBoolean(false)
            return AudioObjectHasProperty(id, &address)
                && AudioObjectIsPropertySettable(id, &address, &settable) == noErr
                && settable.boolValue
        }
    }

    private func readSystemVolume(_ id: AudioObjectID) -> Float? {
        let values: [Float]? = [AudioObjectPropertyElement(1), 2].compactMap { channel in
            var address = deviceVolumeAddress(channel: channel)
            var volume: Float = 0
            var size = UInt32(MemoryLayout<Float>.size)
            let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &volume)
            guard status == noErr, size == UInt32(MemoryLayout<Float>.size) else { return nil }
            return volume
        }
        guard let values, values.count == 2 else { return nil }
        return Volume.clamp(values.reduce(0, +) / Float(values.count))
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

/// Owns every tap/aggregate/IOProc on one serial queue. In particular, a
/// pending start is allowed to finish before a device switch tears its objects
/// down, while the menu UI remains free to respond.
private final class AudioRouteWorker: @unchecked Sendable {
    private struct Target {
        var outputID: AudioObjectID
        var name: String
        var usesSystemVolume: Bool
    }

    private struct Snapshot {
        var running = false
        var starting = false
        var error: String?
        var retryAfter = Date.distantPast
    }

    private struct ActiveRoute {
        let outputID: AudioObjectID
        let tapID: AudioObjectID
        let aggregateID: AudioObjectID
        let ioProc: AudioDeviceIOProcID
    }

    private let queue = DispatchQueue(label: "com.soundbar.soundscroller.audio-route", qos: .userInitiated)
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.soundbar.soundscroller", category: "audio")
    private let gain: GainValue
    private var target = Target(outputID: kAudioObjectUnknown, name: "No output", usesSystemVolume: false)
    private var state = Snapshot()
    private var requestQueued = false
    // These fields are accessed only from `queue`.
    private var route: ActiveRoute?

    init(gain: GainValue) {
        self.gain = gain
    }

    var snapshot: (running: Bool, starting: Bool, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (state.running, state.starting, state.error)
    }

    func selectOutput(_ outputID: AudioObjectID, name: String, usesSystemVolume: Bool = false) {
        lock.lock()
        let changed = target.outputID != outputID || target.usesSystemVolume != usesSystemVolume
        target = Target(outputID: outputID, name: name, usesSystemVolume: usesSystemVolume)
        if changed {
            state.running = false
            state.error = nil
            state.retryAfter = .distantPast
        }
        let shouldQueue = !requestQueued
        requestQueued = true
        lock.unlock()

        if shouldQueue { queue.async { self.reconcile() } }
    }

    func retryIfNeeded() {
        lock.lock()
        let eligible = target.outputID != kAudioObjectUnknown
            && !state.running
            && !state.starting
            && !requestQueued
            && Date() >= state.retryAfter
        if eligible { requestQueued = true }
        lock.unlock()

        if eligible { queue.async { self.reconcile() } }
    }

    private func reconcile() {
        let desired: Target
        lock.lock()
        desired = target
        requestQueued = false
        lock.unlock()

        if let route, route.outputID != desired.outputID || desired.usesSystemVolume {
            teardown(route)
            self.route = nil
            publish(running: false, starting: false, error: nil)
        }

        guard desired.outputID != kAudioObjectUnknown else {
            if let route {
                teardown(route)
                self.route = nil
            }
            publish(running: false, starting: false, error: nil, retryAfter: .distantPast)
            return
        }
        if desired.usesSystemVolume {
            publish(running: true, starting: false, error: nil, retryAfter: .distantPast)
            return
        }
        if route != nil { return }

        lock.lock()
        let shouldStart = !state.starting && Date() >= state.retryAfter
        if shouldStart {
            state.running = false
            state.starting = true
            state.error = nil
            state.retryAfter = Date().addingTimeInterval(5)
        }
        lock.unlock()
        guard shouldStart else { return }

        do {
            let newRoute = try makeRoute(for: desired)
            let latest = currentTarget()
            guard latest.outputID == desired.outputID else {
                teardown(newRoute)
                publish(running: false, starting: false, error: nil, retryAfter: .distantPast)
                reconcile()
                return
            }
            route = newRoute
            publish(running: true, starting: false, error: nil)
            logger.info("Audio route started on \(desired.name, privacy: .public)")
        } catch {
            let latest = currentTarget()
            guard latest.outputID == desired.outputID else {
                publish(running: false, starting: false, error: nil, retryAfter: .distantPast)
                reconcile()
                return
            }
            let message = error.localizedDescription
            publish(
                running: false,
                starting: false,
                error: message,
                retryAfter: Date().addingTimeInterval(5)
            )
            logger.error("Audio route failed: \(message, privacy: .public)")
        }
    }

    private func makeRoute(for target: Target) throws -> ActiveRoute {
        guard #available(macOS 14.2, *) else {
            throw RouteFailure("macOS 14.2 or newer is required.")
        }
        guard let outputUID = deviceString(target.outputID, selector: kAudioDevicePropertyDeviceUID) else {
            throw RouteFailure("The selected output has no device UID.")
        }

        var tapID = AudioObjectID(kAudioObjectUnknown)
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
        var didStart = false
        defer {
            if !didStart {
                if let ioProc, aggregateID != kAudioObjectUnknown {
                    _ = AudioDeviceDestroyIOProcID(aggregateID, ioProc)
                }
                if aggregateID != kAudioObjectUnknown {
                    _ = AudioHardwareDestroyAggregateDevice(aggregateID)
                }
                if tapID != kAudioObjectUnknown {
                    _ = AudioHardwareDestroyProcessTap(tapID)
                }
            }
        }

        // Exclude this app so its own UI audio never feeds back into the tap.
        let excluded = processObject(for: getpid()).map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.name = "Sound Scroller master volume"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        let createTap = AudioHardwareCreateProcessTap(description, &tapID)
        guard createTap == noErr, tapID != kAudioObjectUnknown else {
            throw RouteFailure("Could not capture system audio (\(createTap)). Allow Sound Scroller in Screen & System Audio Recording.")
        }
        guard let tapUID = deviceString(tapID, selector: kAudioTapPropertyUID) else {
            throw RouteFailure("The audio tap has no UID.")
        }

        let aggregateUID = "SoundScroller-\(UUID().uuidString)"
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: aggregateUID,
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true
            ]],
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false
        ]
        let createAggregate = AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregateID)
        guard createAggregate == noErr, aggregateID != kAudioObjectUnknown else {
            throw RouteFailure("Could not create audio route (\(createAggregate)).")
        }
        guard waitUntilReady(aggregateID) else {
            throw RouteFailure("The audio route did not become ready.")
        }

        let gain = gain
        let createProc = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) { _, input, _, output, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let outputs = UnsafeMutableAudioBufferListPointer(output)
            // Hardware input streams precede the global stereo tap buffer.
            let source = inputs.last
            for index in 0..<outputs.count {
                let buffer = outputs[index]
                guard let destination = buffer.mData else { continue }
                let sampleCount = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let dest = destination.assumingMemoryBound(to: Float.self)
                guard let source, let sourceData = source.mData else {
                    memset(destination, 0, Int(buffer.mDataByteSize))
                    continue
                }
                let inputSamples = Int(source.mDataByteSize) / MemoryLayout<Float>.size
                let src = sourceData.assumingMemoryBound(to: Float.self)
                let channels = max(1, Int(buffer.mNumberChannels))
                let frames = min(sampleCount / channels, inputSamples / 2)
                let level = gain.value
                for frame in 0..<frames {
                    for channel in 0..<channels {
                        let value = src[frame * 2 + min(channel, 1)] * level
                        dest[frame * channels + channel] = min(1, max(-1, value))
                    }
                }
                for sample in (frames * channels)..<sampleCount { dest[sample] = 0 }
            }
        }
        guard createProc == noErr, let ioProc else {
            throw RouteFailure("Could not open audio route (\(createProc)).")
        }

        logger.info("Starting audio route on \(target.name, privacy: .public)")
        let startResult = AudioDeviceStart(aggregateID, ioProc)
        guard startResult == noErr else {
            throw RouteFailure("Could not start audio route (\(startResult)).")
        }
        didStart = true
        return ActiveRoute(outputID: target.outputID, tapID: tapID, aggregateID: aggregateID, ioProc: ioProc)
    }

    private func waitUntilReady(_ device: AudioObjectID) -> Bool {
        for _ in 0..<10 {
            if isAlive(device) { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return isAlive(device)
    }

    private func isAlive(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }

    private func teardown(_ route: ActiveRoute) {
        _ = AudioDeviceStop(route.aggregateID, route.ioProc)
        _ = AudioDeviceDestroyIOProcID(route.aggregateID, route.ioProc)
        _ = AudioHardwareDestroyAggregateDevice(route.aggregateID)
        if #available(macOS 14.2, *) {
            _ = AudioHardwareDestroyProcessTap(route.tapID)
        }
    }

    private func publish(
        running: Bool,
        starting: Bool,
        error: String?,
        retryAfter: Date? = nil
    ) {
        lock.lock()
        state.running = running
        state.starting = starting
        state.error = error
        if let retryAfter { state.retryAfter = retryAfter }
        lock.unlock()
    }

    private func currentTarget() -> Target {
        lock.lock()
        defer { lock.unlock() }
        return target
    }

    private func deviceString(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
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

    private func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids {
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var found: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(id, &pidAddress, 0, nil, &pidSize, &found) == noErr, found == pid {
                return id
            }
        }
        return nil
    }

    private struct RouteFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

/// The IOProc reads this aligned scalar. Main-actor writes do not take a lock
/// inside the realtime callback.
final class GainValue: @unchecked Sendable {
    nonisolated(unsafe) var value: Float = 1
}
