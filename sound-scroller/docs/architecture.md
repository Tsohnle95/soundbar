# Sound Scroller architecture

This document owns Sound Scroller's component responsibilities, audio/input flow, state ownership, lifecycle, and correctness constraints. `Package.swift`, the Swift sources, generated app metadata in `scripts/build-app.sh`, and executable tests remain authoritative for implementation details. User setup and permission recovery live in the [README](../README.md).

## Runtime boundary and component map

Sound Scroller is an independent macOS menu-bar app in one SwiftPM executable target. It does not share code or runtime state with Soundbar.

| Responsibility | Owner | Does not own |
| --- | --- | --- |
| Menu-bar/window UI, user-visible state, saved master volume, input fan-in | `ScrollerApp.swift` (`ScrollerApp`, `ScrollerPanel`, `ScrollerController`) | Core Audio tap/aggregate construction or low-level HID decoding |
| Default-output tracking; proxy-device setup and writable system volume; serial fallback tap/aggregate/IOProc lifecycle and real-time software gain | `AudioRouter.swift` (`AudioRouter`, `AudioRouteWorker`, `GainValue`) | UserDefaults, UI, input permissions, or per-process volume |
| Volume bounds and keyboard increment | `Volume.swift` (`Volume`) | Persistence, device routing, or mute UI state |
| Session media-key capture, native-event redirection, and fallback observation | `MediaKeys.swift` (`MediaKeys`) | Audio gain or device selection |
| Matching Corsair device via IOKit or CoreHID | `CorsairWheel.swift`, `CoreHIDWheel.swift` | General-purpose HID support or audio routing |
| Legacy replacement HUD view | `VolumeHUD.swift` (`VolumeHUD`) | Active input flow; the controller does not present it |

There is no public module API: these types are implementation details of the executable. `VolumeTests.swift` is the current automated behavioral evidence for volume step/clamp math.

## Master-volume flow

1. `ScrollerController` loads `masterVolume` from `UserDefaults.standard`, clamps it through `Volume`, and seeds `AudioRouter.gain`. A missing saved value defaults to full volume. `previousVolume` is an in-memory mute restore value initialized to 0.5.
2. Initialization and a one-second timer call `refresh()` on the main actor. If the bundled Proxy Audio Device HAL plug-in is present and a Scarlett Solo USB is available, `AudioRouter` configures the proxy to forward to the Scarlett and selects it as the macOS default. A writable system volume control switches routing to native volume. Otherwise, the router follows the current default through the software path.
3. One serial background queue owns fallback route creation, start, stop, and teardown so a slow HAL call cannot block the menu UI. On an output change, the worker stops the old route before creating its replacement. If a route fails while the output remains selected, it retries after five seconds.
4. On macOS 14.2 or newer, the fallback worker creates a private global process tap configured as muted-when-tapped. It excludes Sound Scroller's process when Core Audio resolves that process object. It creates one private aggregate device containing the selected output and the tap, with drift compensation enabled, waits briefly for the aggregate's alive/ready property, then starts an IOProc. The IOProc reads the tap stream from the final input buffer and applies shared software gain, clamps samples to `[-1, 1]`, and writes silence when the tap stream is unavailable.
5. When the virtual output is active, `setVolume` writes the device's writable system volume property and persists the same scalar in `masterVolume`. Startup restores that saved app value to the virtual device. Slider and keyboard/HID changes use this one scalar; mute restore remembers the prior nonzero volume for the current session.

The app has no persistent aggregate-device configuration. The worker stops and destroys a successfully started IOProc before destroying the aggregate, then destroys the tap. A start failure destroys the unstarted IOProc, aggregate, and tap in order. A successful output change tears down the old route before creating the new one. Process exit also releases the app's private Core Audio objects.

## Input and UI flow

`MediaKeys`, `CorsairWheel`, and `CoreHIDWheel` normalize their recognized events to `MediaKeys.Key` (`up`, `down`, `mute`). On macOS 15 and later, `CoreHIDWheel` monitors only the three Consumer Control volume usages and does not publish per-report diagnostics to SwiftUI. When a writable virtual output is active, the active session event tap consumes original volume-key events and replays them with the menu-bar display's center coordinates. Replayed events carry a private marker so the tap passes them through without a loop. On the tested multi-display setup, macOS placed its native popup on the focused display despite those coordinates; the user confirmed that placement is acceptable. Popup placement remains controlled by macOS. HID events are matched to native events for 200 ms; HID-only events wait 120 ms for a matching native event before being replayed, and native volume is read back after 100 ms. If the virtual output is unavailable, the app updates software gain. The app does not present the legacy `VolumeHUD` view.

`MediaKeys` first attempts an active session event tap after Input Monitoring access is available. If active event-tap creation fails, it registers an `NSEvent` global monitor; that fallback can observe keys but cannot redirect original native events. HID-only inputs can still be posted as system-defined volume keys. The controller does not present the legacy `VolumeHUD` view.

`CoreHIDWheel` is used on macOS 15 and later; `CorsairWheel` uses IOKit input callbacks on earlier supported systems. The app does not run both watchers for the same Corsair device. Each recognizes Consumer Control usages for volume up/down/mute. These are device-specific implementations, not general HID support.

The SwiftUI window and menu-bar popover share one `ScrollerController`. The panel displays current output, volume, route errors, keyboard permission state, and status. Media-key events pass through to macOS; Sound Scroller does not display a second HUD.

## State, permissions, and failure behavior

- Persisted state: `UserDefaults.standard["masterVolume"]` is the saved master gain. On startup, the saved gain is restored to a writable virtual system output. The mute restore value is session-only.
- Live audio state: `GainValue.value` is the scalar shared with the fallback Core Audio IOProc. The serial worker owns the tap, aggregate, IOProc, and start retry state; a lock protects only its shared target and status values. The virtual driver owns its forwarding stream and system-visible volume controls. Keep UI work, logging, locks, and blocking operations out of the realtime callback; any synchronization changes must be reviewed for callback safety.
- Device state: `AudioRouter` reads the current default output ID/name and polls rather than subscribing to a device-change listener. `AudioRouteWorker` owns fallback route resources and reports running/error state back through the snapshot.
- Access: audio capture uses the macOS Screen & System Audio Recording permission and bundle usage description. `ScrollerController` requests Accessibility and Listen Event access and checks their current status; `MediaKeys` uses Listen Event access for its active event tap or global monitor. `CoreHIDWheel` relies on CoreHID/macOS behavior, and `CorsairWheel` uses IOKit HID access. TCC/signing behavior depends on the built app identity.
- Failures: tap, aggregate, IOProc, and start failures surface as route errors; an unavailable default device leaves the route stopped. A failed route is retried on the timer after the retry interval. The UI reports while the route is starting. Input sources report status through the controller. The UI's `keysReady` reflects whether a source's `start()` call succeeded; it does not prove a matching device is present or that events arrive.
- Trust boundary: the app captures outgoing system audio only on the software fallback path and excludes its own process from the tap when Core Audio resolves the process object. The bundled third-party legacy HAL plug-in runs inside the system audio service and requires administrator installation. The installer updates only a matching Proxy Audio Device bundle, verifies a backup before replacement, and restarts `coreaudiod`; it does not disable macOS security. Direct validation must verify forwarding, writable volume, and recovery on the target OS.

For changes to audio routing, trace the default device → process tap → aggregate → IOProc → physical output path, the `GainValue` producer/consumer, teardown on route replacement, surfaced errors, and direct on-device validation with permission and the target interface. For keyboard changes, trace each producer → normalized key → controller state/persistence and verify media-key pass-through plus HID input on hardware. Current automated tests cover only volume stepping/clamping; the [README](../README.md) describes required direct audio and permission checks.
