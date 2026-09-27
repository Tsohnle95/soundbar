# Soundbar architecture

## Scope and owners

This document owns the current Soundbar code map, component responsibilities, important contracts and invariants, lifecycle, cross-component change paths, and test navigation. The [repository instructions](../../AGENTS.md) and [shared execution protocol](../../docs/agent-execution.md) own agent workflow. The [README](../README.md) owns setup, app use, permission steps, and developer commands. `Package.swift`, source, tests, `Makefile`, and CI remain the authorities for exact configuration and executable behavior.

Soundbar is an independent SwiftPM macOS menu-bar mixer. The `Soundbar` executable depends on `SoundbarCore`; the app target owns the menu-bar UI and engine selection, while the core target owns audio discovery, device control, persistence, and engine implementations. There is no runtime dependency on Sound Scroller.

## Component map

| Area | Implementation | Responsibility |
| --- | --- | --- |
| App startup and engine choice | [`MixerApp.swift`](../Sources/Soundbar/MixerApp.swift) | Hosts the `MenuBarExtra`, selects the mock, detector, or tap engine from `SOUNDBAR_ENGINE` (tap is the default), attaches change notification, and starts the engine. |
| Mixer UI | [`MixerView.swift`](../Sources/Soundbar/MixerView.swift), [`AppRowView.swift`](../Sources/Soundbar/AppRowView.swift) | Displays active apps, per-app controls, output selection, master volume, refresh, and engine errors. It delegates changes through `AudioEngine`. |
| UI/core contract and values | [`AudioEngine.swift`](../Sources/SoundbarCore/AudioEngine.swift), [`Models.swift`](../Sources/SoundbarCore/Models.swift) | Defines the main-actor engine interface and the app/device values exchanged with the UI. |
| Engine modes | [`MockEngine.swift`](../Sources/SoundbarCore/MockEngine.swift), [`DetectorEngine.swift`](../Sources/SoundbarCore/DetectorEngine.swift), [`TapEngine.swift`](../Sources/SoundbarCore/TapEngine.swift) | Supplies in-memory UI behavior, live detection without per-app gain, and live per-app gain respectively. |
| Process discovery | [`ProcessDetector.swift`](../Sources/SoundbarCore/ProcessDetector.swift) | Queries CoreAudio for process objects currently producing output and resolves process IDs and app metadata. It does not capture audio. |
| Output device control | [`DeviceManager.swift`](../Sources/SoundbarCore/DeviceManager.swift) | Lists output devices, reads/writes the current system default output, and reads/writes that device's master volume. Selecting an output changes the system default. |
| Process tap and mixer | [`ProcessTap.swift`](../Sources/SoundbarCore/ProcessTap.swift) | Creates/destroys CoreAudio process taps and private aggregate devices, runs the shared mixer IOProc, and defines tap errors and gain/stat cells. |
| Saved app preferences | [`PersistenceStore.swift`](../Sources/SoundbarCore/PersistenceStore.swift) | Stores per-app volume, mute, and hidden bundle IDs in `UserDefaults`. Values are keyed by bundle ID; an app without one is not saved. |
| Pure helpers | [`GainMath.swift`](../Sources/SoundbarCore/GainMath.swift), [`RingBuffer.swift`](../Sources/SoundbarCore/RingBuffer.swift) | Provides tested scalar/buffer gain math and a lock-backed float ring buffer. The ring buffer has no production call site and is not real-time safe. |

The dependency direction is `Soundbar` UI → `SoundbarCore` contract and implementations → Apple frameworks (SwiftUI/AppKit/CoreAudio/Foundation). `SoundbarCore` does not depend on the app target. The current package has no external Swift package dependencies.

## Contracts and state ownership

- `AudioEngine` is `@MainActor`. The UI reads its app/device lists and master volume, calls its control methods, and receives `onChange` notifications. Keep UI changes behind this contract so the three engine modes remain usable by the same views.
- Each engine owns its current app/device snapshot and master-volume display value. The detector supplies the currently sounding process IDs; `NSRunningApplication` supplies names and bundle IDs for display.
- `DeviceManager` reads and writes system audio state through CoreAudio. The output picker changes the global default output device, not a Soundbar-only routing preference. `TapEngine` rebuilds its aggregate after that change because the aggregate is bound to an output UID.
- `PersistenceStore` owns saved app preferences in `UserDefaults`. Its keys are versioned, but the current implementation has no migration routine; preserve existing values or define a migration when changing that schema. Runtime tap objects and their `GainCell`s are owned by `TapEngine`; `ProcessTap` owns CoreAudio tap/aggregate/IOProc creation and teardown.
- During refresh/reconciliation, a tap is created lazily for an app whose effective volume is not 100% or which is muted. A direct slider event calls `ensureAppTap` before applying its new value, so it can also create a tap when the requested value is 100%. `TapFactory.makeTap` creates a private `CATapDescription(stereoMixdownOfProcesses:)` with `mutedWhenTapped`; it reads the HAL-assigned tap UID when available and otherwise falls back to the description UUID. Each adjusted process has one tap, but all taps share one aggregate and one IOProc. The IOProc sums tapped streams into the selected output and clamps the result. Do not replace this topology with one output-driving aggregate per app: multiple aggregates would compete to write to the same output buffers.
- The IOProc reads the gain/mute cells while controls update them. Keep its real-time path allocation-free and avoid adding locks or UI/AppKit work there. `FloatRingBuffer` currently uses `NSLock` and is not part of that path.
- The periodic refresh removes taps for processes no longer producing output and notices device changes through polling. There is no default-output property listener yet; refresh is scheduled once per second.
- `TapEngine.stop()` invalidates its timer, stops/destroys the mixer IOProc and aggregate, and releases taps. `EngineHolder` starts the selected engine but does not currently call `stop()` from deinitialization or an app-termination hook. Preserve the explicit cleanup behavior if lifecycle wiring changes; do not assume `stop()` is currently invoked on quit.

## Important flows and recovery

### Startup and app discovery

`SoundbarApp` creates `EngineHolder`; the holder selects an engine, connects `onChange`, and calls `start()`. Live engines refresh immediately and then every second. `ProcessDetector` queries CoreAudio's process-object list, filters for processes producing output, resolves app metadata, and sorts rows by name. The engine overlays current session or saved preferences, filters hidden bundle IDs, refreshes output-device/master-volume state, and notifies the UI.

### Per-app gain and mute

The UI sends a PID and new value through `AudioEngine`. `TapEngine` clamps volume to 0–200%; mute and volume state are held in its `GainCell` and saved by bundle ID. A non-default value or mute creates a process tap lazily. The HAL-assigned tap UID is read back when available; otherwise the process-tap description UUID is used. Those UIDs are placed in one private aggregate with the selected output. The shared IOProc applies each tap's gain and sums the streams. Returning to unity without mute does not currently remove a tap until the process exits or the engine stops.

`DetectorEngine` can show live processes and control system master volume without capture permission, but per-app gain/mute only update local displayed/saved state and surface an explanatory message; they do not alter audio in detector mode. The mock engine is in-memory only.

### Permission, failures, and fail-open behavior

Process taps require macOS 14.2 or later and System Audio permission. CoreAudio tap creation/aggregate/IOProc errors are converted to `TapError` text and exposed by `AudioEngine.tapError` for the UI. When the mixer runs but receives no tap signal for several refresh ticks while an adjusted app is active, `TapEngine.watchdogMixer()` reports the problem and releases the mixer and all active taps so tapped apps can play normally. It does not erase saved preferences or latch into detector-only mode; a later `refresh()` reloads the non-default values and can recreate the same failing tap route.

The bundle identifier and `NSAudioCaptureUsageDescription` are operational inputs to macOS privacy behavior; the packaging script and README contain their concrete setup. Do not change capture behavior, bundle identity, aggregate topology, or recovery semantics without tracing the full flow and validating on a Mac with the relevant permission and output device.

## Change-path router

| Change or symptom | Trace these owners | Existing evidence |
| --- | --- | --- |
| Per-app slider or mute button | `AppRowView.body` → `AudioEngine` → `TapEngine.setVolume(_:for:)` / `setMuted(_:for:)` → `ensureAppTap(for:)` → `rebuildMixerIfNeeded(extraChange:)` → `TapFactory.startMixerIO(on:cells:stats:)` | [`GainMathTests.swift`](../Tests/SoundbarTests/GainMathTests.swift) covers the standalone math helper, not the IOProc gain path. |
| Master volume or output picker | `MixerView.body` → `AudioEngine` → `DeviceManager.setMasterVolume(_:)` / `setDefaultOutputDevice(_:)`; tap mode uses `TapEngine.selectOutputDevice(_:)` and rebuilds the aggregate | No unit test covers master-device interaction or aggregate rebuild. |
| App appears/disappears or saved values look wrong | `ProcessDetector.soundingApps(saved:)` → engine `refresh()` → `PersistenceStore.savedVolume(for:)` / `savedMute(for:)` → `MixerView` | [`PersistenceTests.swift`](../Tests/SoundbarTests/PersistenceTests.swift) checks isolated `UserDefaults` round trips, not live process discovery. |
| Tap is denied, app audio becomes silent, or device switch breaks gain | `TapEngine.reconcileTaps()` / `selectOutputDevice(_:)` / `watchdogMixer()` → `ProcessDetector.processObjectID(forPID:)` / `DeviceManager.deviceUID(for:)` → `TapFactory.makeTap(forProcess:name:)`, `makeMixerAggregate(outputUID:tapUIDs:)`, and `startMixerIO(on:cells:stats:)` → UI `tapError` | Existing tests do not exercise CoreAudio taps, permission prompts, device changes, or watchdog recovery. See the README's manual permission guidance; real audio acceptance needs direct macOS validation. |
| Bundle launch, privacy prompt, or app packaging changes | `scripts/build-app.sh` (writes bundle `Info.plist` inline), `Resources/Soundbar.entitlements`, and README | `Resources/Info.plist` is not consumed by the current packaging script. The package build and unit tests do not verify Finder launch, signing, TCC prompts, or appearance. |

## Validation map and limits

The test target contains three focused suites:

- [`GainMathTests.swift`](../Tests/SoundbarTests/GainMathTests.swift): mute, clamp, scalar/bulk scaling, and percent conversion.
- [`RingBufferTests.swift`](../Tests/SoundbarTests/RingBufferTests.swift): read/write and overflow behavior for the isolated ring buffer.
- [`PersistenceTests.swift`](../Tests/SoundbarTests/PersistenceTests.swift): volume/mute round trips in a temporary `UserDefaults` suite.

The current CI workflow builds and runs the package test target on `macos-15` with Swift 6.0. Those checks do not exercise SwiftUI interaction, actual CoreAudio device behavior, System Audio authorization, process-tap topology, restart recovery, or app-bundle launch/signing. The package's macOS deployment declaration, tap API availability, build script, and public README express different platform surfaces; consult those sources before making a support claim. The user-facing README documents currently advertised requirements and manual setup.
