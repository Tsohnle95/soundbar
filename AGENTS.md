# Repository guidance

This repository contains one macOS Swift package with one menu-bar app: Soundbar. `Package.swift`, source/configuration, and tests are authoritative for technical facts; these instructions route work to those owners.

## Load context progressively

Read this file, then the applicable project `AGENTS.md`, then the task-relevant canonical docs, then only the needed symbols and tests. Expand the search when evidence shows another boundary is involved. The shared execution modes, planning, validation, recovery, and documentation rules live in [`docs/agent-execution.md`](docs/agent-execution.md). For multi-phase work that needs handoff or recovery, use [`.agent/tasks/`](.agent/tasks/) and its task file convention.

## Projects and commands

| Project | Implementation and responsibility | Project instructions |
| --- | --- | --- |
| [Soundbar](soundbar/README.md) | `soundbar/Sources/SoundbarCore/` owns per-process audio models, discovery, device selection, persistence, total-volume routing through the virtual output, per-app gain, diagnostics, and Core Audio engines; `soundbar/Sources/Soundbar/` owns the SwiftUI menu-bar interface and keyboard/HID input. The vendored Proxy Audio Device HAL source and its build/install scripts live under `soundbar/Vendor/ProxyAudioDevice/` and `soundbar/scripts/`. | [`soundbar/AGENTS.md`](soundbar/AGENTS.md) |

There is one package. From the repository root:

```sh
make build
make test
```

Those targets build and test the Soundbar package. There are no external package dependencies or separate install step; use SwiftPM with a Swift 6.0-or-newer macOS toolchain. The full local gate is `make build && make test`. App packaging is `make apps`; it runs the Soundbar script and writes the generated `Soundbar.app`. The Soundbar packaging script replaces its existing generated bundle, so inspect and preserve any existing artifact before invoking it. Engine launch modes are listed in `Makefile` and the app README.

The package manifest sets the Swift tools version and macOS deployment target. No CI workflow file (`.github/workflows/build.yml`) is present in this checkout, so there is no CI claim to make. The manifest currently has no external Swift package dependencies or lockfiles. Do not claim that CI covers hardware, privacy prompts, interactive appearance, keyboard/HID input, or runtime audio routing.

Use PATCH for localized work, FEATURE for coordinated work with known architecture, PROJECT for high-risk or uncertain work, and BATCH to triage independent outcomes; the protocol defines the exact loop and task-file threshold. Seek approval only for an actual authorization boundary, such as a required destructive or outside-workspace action, not for ordinary reversible edits.

## Task router

| Symptom or change | Canonical docs | Likely implementation | Behavioral evidence |
| --- | --- | --- | --- |
| Soundbar app list, per-app controls, or engine mode | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md), [`soundbar/README.md`](soundbar/README.md) | `soundbar/Sources/Soundbar/MixerApp.swift`, `MixerView.swift`, `AppRowView.swift`; `soundbar/Sources/SoundbarCore/AudioEngine.swift`, `DetectorEngine.swift`, `MockEngine.swift`, `TapEngine.swift` | `soundbar/Tests/SoundbarTests/` |
| Soundbar process discovery, audio taps, device changes, persistence, or realtime gain | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md) | `ProcessDetector.swift`, `DeviceManager.swift`, `ProcessTap.swift`, `TapEngine.swift`, `PersistenceStore.swift`, `GainMath.swift`, `RingBuffer.swift` under `soundbar/Sources/SoundbarCore/` | Soundbar tests; runtime tap/device behavior also needs macOS permission and audio-device validation |
| Total volume, virtual output, or missing audio support | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md), [`soundbar/README.md`](soundbar/README.md) | `soundbar/Sources/SoundbarCore/ProxyOutput.swift`, `DeviceManager.swift`, `TapEngine.swift`; `soundbar/Vendor/ProxyAudioDevice/`, `soundbar/scripts/build-audio-driver.sh`, `soundbar/scripts/install-audio-driver.sh` | No unit test; proxy selection, device volume, and the admin install need direct macOS validation |
| Keyboard volume keys or Corsair wheel | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md), [`soundbar/README.md`](soundbar/README.md) | `soundbar/Sources/Soundbar/KeyboardController.swift`, `soundbar/Sources/Soundbar/Input/{Volume,MediaKeys,CorsairWheel,CoreHIDWheel}.swift` | `Volume.step`/clamp only; Keyboard/HID permissions and matching hardware need direct validation |
| Build/test/packaging failure or supported-toolchain question | [`soundbar/README.md`](soundbar/README.md), package manifest, `Makefile` | `soundbar/Package.swift` or `soundbar/scripts/build-app.sh` | Run the package build/tests; packaging and platform behavior need their documented direct checks |

## Safety, ownership, and completion

Inspect `git status`, discover nested `AGENTS.md`, preserve existing changes/artifacts, and never reset, clean, stash, overwrite, inspect secret values, or commit unowned work. Keep process/docs work product-neutral. Source/configuration/tests own implementation truth; READMEs serve users; each durable architecture fact has one canonical owner. Follow [`docs/agent-execution.md`](docs/agent-execution.md) for the full definition of done, validation, and checkpoint/commit rules.
