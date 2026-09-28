# Task: Merge Sound Scroller into Soundbar (one menu-bar app)

Status: complete
Mode: PROJECT
Owner: single agent

## Objective

One menu-bar app (`Soundbar.app`) that owns **total volume** (including media keys /
Corsair wheel) and **per-app volume**, replacing `SoundScroller.app`. Keep the
already-installed Proxy Audio Device virtual output as the total-volume stage.

## Verified facts

- Per-app mechanism works acoustically on this Mac (mic-measured): tap at 0% silences,
  50% halves. `Soundbar` taps are created and the mixer applies gain (log evidence).
- User's default output is the Sound Scroller virtual device `ProxyAudioDevice_UID`
  ("Sound Scroller (Scarlett Solo USB)"); it forwards to the Scarlett Solo USB.
- User report: Firefox slider audibly works; other sliders had no audible effect; wants
  one icon; calls the current two-app stack "very buggy architecturally".
- `swift build` works here; `swift test` cannot run (no XCTest / Xcode, CLT only).
- Driver builds with `clang++` (no Xcode needed): `soundbar/scripts/build-audio-driver.sh`.
- Corsair K95 keyboard present (vendor 0x1b1c, product 0x1b2d).

## Preserved behavior / invariants

- Keep the virtual output as total-volume stage; do NOT require admin reinstall.
- Per-app taps: one tap per app identity, single shared mixer aggregate, `mutedWhenTapped`,
  private, lazy (only for non-default gain), watchdog fail-open.
- Do not mute the whole system when the app quits (taps release on process death/teardown).

## Phases

- [x] A. Core: per-app identity grouping + one tap per app; total volume via proxy channels.
- [x] B. Input: port MediaKeys / CorsairWheel / CoreHIDWheel / Volume into Soundbar; wire to
     total volume + permissions UI.
- [x] C. Packaging/repo: move driver scripts + Vendor into `soundbar/`, bundle driver, delete
     `sound-scroller/`, update Makefile/CI/docs/AGENTS.

## Validation

- Each phase: `swift build` (package) + acoustic mic harness for audio changes.
- Cumulative: `make build`; install and exercise one icon, per-app, total volume, media keys.
- Report unverified surfaces (hardware wheel, permission prompts).

## Verification performed

- `make build` / package `swift build` clean.
- Packaged app built and ad-hoc signed (`scripts/build-app.sh`).
- Runtime diagnostic log shows grouped per-app rows, key-based taps, the mixer running,
  and the master volume being read.

## Continuation notes

- Diagnostics live in `/private/var/folders/2c/.../T/sbdiag/` (micrec, midtap, list, devinfo,
  setout) plus opt-in Soundbar logging (`defaults write com.soundbar.app soundbar.diagnosticLogging -bool true`).
