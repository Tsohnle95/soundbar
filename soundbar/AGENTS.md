# Soundbar agent notes

Follow the [repository instructions](../AGENTS.md) and the shared [execution protocol](../docs/agent-execution.md). This file contains Soundbar-specific routing and safety notes only.

## Start here

- [Architecture](docs/architecture.md) owns Soundbar's component boundaries, contracts, state, lifecycle, and test map.
- [README](README.md) owns user setup/use guidance, developer run modes, package commands, app packaging, virtual-output install, and System Audio/keyboard permission steps.
- The SwiftPM manifest, source, tests, and root `Makefile` are authoritative for package/platform configuration, implementation, behavior, and commands. No CI workflow file is present in this checkout.

For package-local compile checks, run `swift build` and `swift test` from this directory. `swift test` cannot run on the current development machine (Command Line Tools only, no XCTest/Xcode). The root `make build` and `make test` commands cover this one package.

## Task router

| Symptom or change | Canonical docs | Likely implementation | Behavioral evidence |
| --- | --- | --- | --- |
| App list, per-app controls, or engine mode | [Architecture](docs/architecture.md), [README](README.md) | `Sources/Soundbar/MixerApp.swift`, `MixerView.swift`, `AppRowView.swift`; `Sources/SoundbarCore/AudioEngine.swift`, `DetectorEngine.swift`, `MockEngine.swift`, `TapEngine.swift` | `Tests/SoundbarTests/` |
| Total volume, virtual output, or missing audio support | [Architecture](docs/architecture.md), [README](README.md) | `Sources/SoundbarCore/ProxyOutput.swift`, `DeviceManager.swift`, `TapEngine.swift`; the driver `Vendor/ProxyAudioDevice/` and `scripts/build-audio-driver.sh` / `scripts/install-audio-driver.sh` now live here | No unit test; proxy selection and device volume need direct macOS validation |
| Keyboard volume keys or Corsair wheel | [Architecture](docs/architecture.md), [README](README.md) | `Sources/Soundbar/KeyboardController.swift`, `Sources/Soundbar/Input/{Volume,MediaKeys,CorsairWheel,CoreHIDWheel}.swift` | `Volume.step`/clamp only; permissions and matching hardware need direct validation |
| Process discovery, taps, device changes, persistence, or realtime gain | [Architecture](docs/architecture.md) | `ProcessDetector.swift`, `DeviceManager.swift`, `ProcessTap.swift`, `TapEngine.swift`, `PersistenceStore.swift`, `GainMath.swift`, `RingBuffer.swift` under `Sources/SoundbarCore/` | Soundbar tests; runtime tap/device behavior also needs macOS permission and audio-device validation |
| Diagnostics | [Architecture](docs/architecture.md) | `Sources/SoundbarCore/DiagLog.swift`; enable with `SOUNDBAR_DIAG=1` or `defaults write com.soundbar.app soundbar.diagnosticLogging -bool true` | Writes `~/Library/Logs/Soundbar.log` |
| Build/test/packaging failure or supported-toolchain question | [README](README.md), package manifest, root `Makefile` | `Package.swift` or `scripts/build-app.sh` | Run the package build/tests; packaging and platform behavior need their documented direct checks |

## Soundbar-specific safety

`scripts/build-app.sh` removes and recreates `Soundbar.app`, builds the Proxy Audio Device driver, embeds it plus the installer, and ad-hoc signs the app. Run it only when replacing that bundle is intended; ordinary source validation does not require it. `scripts/install-audio-driver.sh` requires administrator privileges and restarts `coreaudiod`. Use the shared protocol for all other execution, Git, planning, and validation decisions.
