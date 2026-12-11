# Soundbar

Windows-style volume mixer for macOS, living in the menu bar: one **total volume**
for the current output plus **per-app sliders** and mute.

## Just use it (no terminal needed)

1. Open **Finder > Applications > Soundbar** (double-click). A speaker icon appears in the top menu bar.
2. First launch: right-click > Open (ad-hoc signature), then allow **System Audio** when prompted:
   System Settings > Privacy & Security > Screen & System Audio Recording > Soundbar on, then relaunch.
3. Click the speaker icon anytime to pick the output device, adjust total volume, and set per-app sliders.
4. Launch at login: System Settings > General > Login Items > + > Soundbar.

Rebuild the app after code changes: `./scripts/build-app.sh`, then `cp -R Soundbar.app /Applications/`.

- Menu-bar popover: total volume, per-app sliders 0-100% (unity is the ceiling), mute
- Live detection via `kAudioHardwarePropertyProcessObjectList` + `IsRunningOutput`
- One row per app: every output process of the same app (browser/Electron helpers included) is grouped by app identity (bundle ID, or a per-process fallback)
- Real gain via `AudioHardwareCreateProcessTap` (`CATapMutedWhenTapped`, `stereoMixdownOfProcesses`) + one shared private aggregate + realtime `IOProc`
- Total volume is the selected output's system volume; the optional virtual output gives USB interfaces a real, settable volume
- Volume keys and the Corsair K95 volume wheel drive total volume
- Persists per-app volume/mute by bundleID

## Virtual output (optional, admin install)

macOS exposes a real, settable system volume for many outputs, but some USB audio
interfaces do not. Soundbar ships the Proxy Audio Device HAL driver for those:
once installed it appears as `Soundbar (<target>)`, forwards to the physical
device (the Scarlett Solo USB when present), and gives the whole system a real
total-volume stage that the slider, the volume keys, and the macOS HUD all share.

Output selection is manual: the app never changes the default output on its own,
so switching to another device in the popover (or in macOS) sticks. Choose
`Soundbar (<target>)` from the popover's output menu when you want the volume
keys and wheel to control that physical device.

Installing the driver is a separate administrator step; the app embeds a copy but
has no in-app install button. The installer reads the driver bundle from a
`Drivers/` folder beside it, so the packaged copy is the ready-to-run one:

```bash
# the app bundle already contains the built driver under Contents/Resources/Drivers
"/Applications/Soundbar.app/Contents/Resources/install-audio-driver.sh"
```

From a source checkout, the same installer is `scripts/install-audio-driver.sh`;
stage the driver it expects beside it first:

```bash
./scripts/build-audio-driver.sh
mkdir -p scripts/Drivers
cp -R .build/audio-driver/ProxyAudioDevice.driver scripts/Drivers/
./scripts/install-audio-driver.sh
```

The installer writes to `/Library/Audio/Plug-Ins/HAL` and briefly restarts
`coreaudiod`. The driver is optional: without it, total volume controls the
selected device directly and per-app gain still works; the app shows a hint when
audio support is missing.

## Keyboard volume control

Volume keys are captured, and the Corsair K95 wheel (vendor `0x1b1c`, product
`0x1b2d`) is read via CoreHID on macOS 15+ or an IOKit HID fallback. When the
output has a settable system volume, the native key is replayed so macOS keeps
drawing its volume HUD; HID-only wheel steps are coalesced and posted as system
volume keys. An output with no settable volume (for example the Scarlett Solo USB
selected directly) has nothing for the keys to change; choose the
`Soundbar (<target>)` output for volume control on that device.

Media keys only need **Input Monitoring** when the selected output has no
settable system volume (for example the Scarlett Solo USB selected directly):
then the app has to intercept the keys itself, and the popover shows **Allow
keyboard volume control** (the prompt also asks for **Accessibility**). With a
settable output such as `Soundbar (<target>)`, macOS changes the volume itself,
the panel says "Volume keys work natively," and no permission is requested.

This bundle is ad-hoc signed. Replacing it can invalidate an existing Input
Monitoring or Accessibility grant: the switch in System Settings can still look
enabled while the new build fails the code-requirement check. After installing a
new build, toggle Soundbar off and back on in that pane (or run
`tccutil reset ListenEvent com.soundbar.app` and grant it again if the popover
asks).

## Diagnostic log

Logging is opt-in and writes `~/Library/Logs/Soundbar.log` (truncated each run):

```bash
defaults write com.soundbar.app soundbar.diagnosticLogging -bool true
# or, for a single run:
SOUNDBAR_DIAG=1 swift run Soundbar
```

## Status

- Phase 1 (mock UI): done — `SOUNDBAR_ENGINE=mock`
- Phase 2 (live detection + total volume, no taps): `SOUNDBAR_ENGINE=detector`
- Phase 3 (real per-app gain): default, or select explicitly with `SOUNDBAR_ENGINE=tap`; requires
  macOS 14.2+ and
  System Audio permission (Settings > Privacy & Security > Screen & System Audio Recording)

The former separate Sound Scroller app has been merged into Soundbar; its keyboard/HID
input and virtual-output total-volume stage now live here.

## Requirements and verification

- `Package.swift` declares Swift tools 6.0 and a macOS 14 deployment target. The tap engine checks for macOS 14.2+ at runtime.
- This checkout has no `.github/workflows/build.yml`; there is no CI workflow file present. The package builds with SwiftPM, and the three unit suites in `Tests/SoundbarTests/` cover gain math, ring-buffer behavior, and persistence. They do not verify audio hardware, privacy prompts, keyboard/HID input, interactive behavior, the virtual-output install, or app signing.
- `swift test` cannot run on the current development machine (Command Line Tools only, no XCTest/Xcode); the suites are unchanged by the merge.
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
SOUNDBAR_SHOW_MIXER=1 swift run Soundbar # open the panel on launch (layout screenshots)
open -n Soundbar.app --args --show-mixer # same for the packaged app
```

To build the local `.app` bundle, run `./scripts/build-app.sh`. The script
replaces `Soundbar.app`, builds the Proxy Audio Device driver with `clang++`
(no Xcode needed), embeds the driver and `install-audio-driver.sh` under
`Contents/Resources`, writes the bundle `Info.plist` inline, and applies
`Resources/Soundbar.entitlements` with an ad-hoc signature. It does not create a
Developer ID distribution or notarize the app; signing/notarization remains on
the roadmap.

For contributor-facing component ownership, audio flow, recovery behavior, and
test limits, see [`docs/architecture.md`](docs/architecture.md).

## Permissions

First tap triggers the System Audio prompt. If denied, errors surface as
`kAudioHardwareIllegalOperationError` with instructions to enable
Settings > Privacy & Security > Screen & System Audio Recording.
Keyboard volume control additionally needs Input Monitoring and Accessibility.
The app does not use private TCC SPI.

## Roadmap

- [x] Phase 1 mock UI
- [x] Phase 2 live detection
- [x] Phase 3 tap skeleton (needs on-device validation with permission granted)
- [x] Merge Sound Scroller into Soundbar (single app, total volume + per-app)
- [ ] Default-output change listener (instant rebuild vs 1s poll)
- [ ] RMS meters from IOProc, headphone hot-swap hardening
- [ ] Launch at Login (`SMAppService`), hide-list settings
- [ ] Developer ID signing + notarization + Sparkle updates
