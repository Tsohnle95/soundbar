# Soundbar

Windows-style per-app volume mixer for macOS, living in the menu bar.

## Just use it (no terminal needed)

1. Open **Finder > Applications > Soundbar** (double-click). A speaker icon appears in the top menu bar.
2. First launch: right-click > Open (ad-hoc signature), then allow **System Audio** when prompted:
   System Settings > Privacy & Security > Screen & System Audio Recording > Soundbar on, then relaunch.
3. Click the speaker icon anytime to adjust per-app sliders.
4. Launch at login: System Settings > General > Login Items > + > Soundbar.

Rebuild the app after code changes: `./scripts/build-app.sh`, then `cp -R Soundbar.app /Applications/`.

Developed on Apple Silicon (M3 Pro) with macOS 14.2+ and the modern CoreAudio
Process Tap API — no virtual driver install or reboot is needed.

- `MenuBarExtra` popover: master volume, output picker, per-app sliders 0-200%, mute
- Live detection via `kAudioHardwarePropertyProcessObjectList` + `IsRunningOutput`
- Real gain via `AudioHardwareCreateProcessTap` (`CATapMutedWhenTapped`) + private aggregate + realtime `IOProc`
- Persists per-app volume/mute by bundleID

## Status

- Phase 1 (mock UI): done — `SOUNDBAR_ENGINE=mock`
- Phase 2 (live detection + master volume, no taps): `SOUNDBAR_ENGINE=detector`
- Phase 3 (real per-app gain): default, or select explicitly with `SOUNDBAR_ENGINE=tap`; requires
  macOS 14.2+ and
  System Audio permission (Settings > Privacy & Security > Screen & System Audio Recording)

BackgroundMusic-style HAL drivers are intentionally not used — fragile on
Sequoia/Tahoe, GPL, admin install. See plan in issues.

## Requirements and verification

- `Package.swift` declares Swift tools 6.0 and a macOS 14 deployment target. The tap engine checks for macOS 14.2+ at runtime.
- The GitHub Actions workflow builds and tests both packages on `macos-15` with Swift 6.0. It does not verify audio hardware, privacy prompts, interactive behavior, or app signing.
- The workflow does not pin a local Xcode or SDK release, and it does not declare a runner architecture. Apple Silicon (M3 Pro) is the development machine documented for this project.
- `NSAudioCaptureUsageDescription` is written into the generated app bundle by `scripts/build-app.sh`; System Audio access is still required for process taps.

## Build

```bash
# build the executable package and run the SoundbarCore test target
swift build
swift test

# run the SwiftUI menu-bar app using the selected macOS SDK
SOUNDBAR_ENGINE=mock swift run Soundbar
SOUNDBAR_ENGINE=detector swift run Soundbar
SOUNDBAR_ENGINE=tap swift run Soundbar   # tap mode is the default; prompts for System Audio permission
```

To build the local `.app` bundle, run `./scripts/build-app.sh`. The script
replaces `Soundbar.app`, writes its bundle `Info.plist` inline, and applies
`Resources/Soundbar.entitlements` with an ad-hoc signature. It does not create a
Developer ID distribution or notarize the app; signing/notarization remains on
the roadmap.

For contributor-facing component ownership, audio flow, recovery behavior, and
test limits, see [`docs/architecture.md`](docs/architecture.md).

## Permissions

First tap triggers the system prompt. If denied, errors surface as
`kAudioHardwareIllegalOperationError` with instructions to enable
Settings > Privacy & Security > Screen & System Audio Recording.
The app does not use private TCC SPI.

## Roadmap

- [x] Phase 1 mock UI
- [x] Phase 2 live detection
- [x] Phase 3 tap skeleton (needs on-device validation with permission granted)
- [ ] Default-output change listener (instant rebuild vs 1s poll)
- [ ] RMS meters from IOProc, headphone hot-swap hardening
- [ ] Launch at Login (`SMAppService`), hide-list settings, boost warning
- [ ] Developer ID signing + notarization + Sparkle updates
