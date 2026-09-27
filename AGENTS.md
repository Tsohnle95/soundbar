# Repository guidance

This repository contains two independent macOS Swift packages: Soundbar and Sound Scroller. Their runtime code is separate. `Package.swift`, source/configuration, CI, and tests are authoritative for technical facts; these instructions route work to those owners.

## Load context progressively

Read this file, then the applicable project `AGENTS.md`, then the task-relevant canonical docs, then only the needed symbols and tests. Expand the search when evidence shows another boundary is involved. The shared execution modes, planning, validation, recovery, and documentation rules live in [`docs/agent-execution.md`](docs/agent-execution.md). For multi-phase work that needs handoff or recovery, use [`.agent/tasks/README.md`](.agent/tasks/README.md) and its template.

## Projects and commands

| Project | Implementation and responsibility | Project instructions |
| --- | --- | --- |
| [Soundbar](soundbar/README.md) | `soundbar/Sources/SoundbarCore/` owns per-process audio models, discovery, device selection, persistence, gain, and Core Audio engines; `soundbar/Sources/Soundbar/` owns the SwiftUI menu-bar interface. | [`soundbar/AGENTS.md`](soundbar/AGENTS.md) |
| [Sound Scroller](sound-scroller/README.md) | `sound-scroller/Sources/SoundScroller/` owns master-volume routing, keyboard/HID inputs, and the menu-bar controls/HUD. | [`sound-scroller/AGENTS.md`](sound-scroller/AGENTS.md) |

There is no shared runtime library between the apps. From the repository root:

```sh
make build
make test
```

Those targets build and test each package in turn. There are no external package dependencies or separate install step; use SwiftPM with a Swift 6.0-or-newer macOS toolchain. The full local gate is `make build && make test`. App packaging is `make apps`; it runs each project's script and writes generated `.app` bundles. In particular, the Soundbar packaging script replaces its existing generated bundle, so inspect and preserve any existing artifact before invoking it. Engine launch modes for Soundbar are listed in `Makefile` and its README.

The package manifests set the Swift tools version and macOS deployment target. GitHub Actions (`.github/workflows/build.yml`) is the current CI authority: it uses `macos-15`, Swift 6.0, and builds/tests each package. The manifests currently have no external Swift package dependencies or lockfiles. Do not claim that CI covers hardware, privacy prompts, interactive appearance, or runtime audio routing.

Use PATCH for localized work, FEATURE for coordinated work with known architecture, PROJECT for high-risk or uncertain work, and BATCH to triage independent outcomes; the protocol defines the exact loop and task-file threshold. Seek approval only for an actual authorization boundary, such as a required destructive or outside-workspace action, not for ordinary reversible edits.

## Task router

| Symptom or change | Canonical docs | Likely implementation | Behavioral evidence |
| --- | --- | --- | --- |
| Soundbar app list, per-app controls, output picker, or engine mode | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md), [`soundbar/README.md`](soundbar/README.md) | `soundbar/Sources/Soundbar/MixerApp.swift`, `MixerView.swift`, `AppRowView.swift`; `soundbar/Sources/SoundbarCore/AudioEngine.swift`, `DetectorEngine.swift`, `MockEngine.swift`, `TapEngine.swift` | `soundbar/Tests/SoundbarTests/` |
| Soundbar process discovery, audio taps, device changes, persistence, or realtime gain | [`soundbar/docs/architecture.md`](soundbar/docs/architecture.md) | `ProcessDetector.swift`, `DeviceManager.swift`, `ProcessTap.swift`, `TapEngine.swift`, `PersistenceStore.swift`, `GainMath.swift`, `RingBuffer.swift` under `soundbar/Sources/SoundbarCore/` | Soundbar tests; runtime tap/device behavior also needs macOS permission and audio-device validation |
| Sound Scroller software volume, output routing, silence, or device changes | [`sound-scroller/docs/architecture.md`](sound-scroller/docs/architecture.md), [`sound-scroller/README.md`](sound-scroller/README.md) | `sound-scroller/Sources/SoundScroller/AudioRouter.swift`, `Volume.swift`, `ScrollerApp.swift` | `sound-scroller/Tests/SoundScrollerTests/VolumeTests.swift`; physical routing needs on-device validation |
| Sound Scroller wheel/media-key input or HUD | [`sound-scroller/docs/architecture.md`](sound-scroller/docs/architecture.md), [`sound-scroller/README.md`](sound-scroller/README.md) | `MediaKeys.swift`, `CorsairWheel.swift`, `CoreHIDWheel.swift`, `VolumeHUD.swift`, `ScrollerApp.swift` | Volume tests cover step/clamp behavior only; keyboard permissions and matching hardware need direct validation |
| Build/test/packaging failure or supported-toolchain question | Project README, package manifest, `Makefile`, `.github/workflows/build.yml` | Relevant `Package.swift` or `scripts/build-app.sh` | Run the affected package's build/tests; packaging and platform behavior need their documented direct checks |

## Safety, ownership, and completion

Inspect `git status`, discover nested `AGENTS.md`, preserve existing changes/artifacts, and never reset, clean, stash, overwrite, inspect secret values, or commit unowned work. Keep process/docs work product-neutral. Source/configuration/tests own implementation truth; READMEs serve users; each durable architecture fact has one canonical owner. Follow [`docs/agent-execution.md`](docs/agent-execution.md) for the full definition of done, validation, and checkpoint/commit rules.
