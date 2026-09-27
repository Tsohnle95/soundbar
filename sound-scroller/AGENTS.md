# Sound Scroller agent routing

This subtree is a standalone SwiftPM macOS executable. Follow the root [`AGENTS.md`](../AGENTS.md) and [`docs/agent-execution.md`](../docs/agent-execution.md) for shared rules. Its architecture and invariants are documented in [`docs/architecture.md`](docs/architecture.md). The [README](README.md) owns user setup, permissions, build/use guidance, and direct hardware caveats.

## Local commands and boundaries

Run from `sound-scroller/`:

```sh
swift build
swift test
./scripts/build-app.sh
```

The package manifest declares Swift tools 6.0 and macOS 14. CI runs the build and tests on macOS with Swift 6.0. The package has a single `SoundScroller` executable target and `SoundScrollerTests`; there is no internal core library, cross-project module, or external Swift package dependency.

## Task router

| Concern | Source | Tests or direct evidence |
| --- | --- | --- |
| Volume range/step and mute math | `Sources/SoundScroller/Volume.swift`, `ScrollerApp.swift` | `Tests/SoundScrollerTests/VolumeTests.swift` |
| Capture, selected output, software gain, Core Audio cleanup | `Sources/SoundScroller/AudioRouter.swift` | No route/IOProc tests; requires macOS audio-device and permission validation |
| Media keys, Corsair HID, device notifications | `Sources/SoundScroller/MediaKeys.swift`, `CorsairWheel.swift`, `CoreHIDWheel.swift` | No input-device tests; requires supported hardware and privacy validation |
| Menu-bar/window state, persisted volume, permissions, HUD | `Sources/SoundScroller/ScrollerApp.swift`, `VolumeHUD.swift` | No UI/lifecycle tests; directly exercise the app on macOS when these surfaces change |

`AudioRouter` and the UI/input integrations are runtime- and permission-sensitive. `swift test` currently covers only volume stepping and bounds; a successful package build does not prove audible routing, wheel delivery, privacy grants, or appearance. Preserve those limitations in validation reports.
