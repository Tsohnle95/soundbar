# Sound Scroller

Sound Scroller makes the macOS system volume, Corsair wheel, media keys, and menu-bar slider control one gain. For the Scarlett Solo USB, the app uses a volume-capable virtual output routed to the Scarlett. The Scarlett remains the physical output, and its hardware monitor knob continues to work. macOS displays its native volume popup; Sound Scroller does not draw a second popup. macOS controls where its popup appears across displays.

## Install and use

1. Run `./scripts/build-app.sh` in this folder.
2. Install the included audio driver by running `SoundScroller.app/Contents/Resources/install-audio-driver.sh`. macOS asks for administrator authentication and briefly restarts its audio service. Updates replace only the matching Proxy Audio Device bundle after verifying and backing up the previous copy in `/private/tmp`.
3. Open `SoundScroller.app`. On its first run, the app configures the virtual output to forward to Scarlett Solo USB and selects it as both the macOS default output and default system output. Sound Settings displays **Sound Scroller (Scarlett Solo USB)** as the output.
4. Click **Allow keyboard control** in the control window. Enable Sound Scroller under System Settings > Privacy & Security > Input Monitoring and Device Control and Data Access (Accessibility on older macOS releases). Reopen the app if needed.
5. Use the Corsair wheel, media keys, or menu-bar slider. The menu slider and macOS system volume operate the same virtual-device level. Set the Scarlett's physical monitor knob to a comfortable level.
6. To restore the previous output choice, select Scarlett Solo USB in Sound Settings. To start Sound Scroller automatically, add `SoundScroller.app` in System Settings > General > Login Items.

The virtual output is routed by the included Proxy Audio Device driver, independently of the app's software tap. The menu slider's level is saved by Sound Scroller and restored when the app opens. If the driver is unavailable, the app falls back to its software route. Quit releases the app's private tap and aggregate; the virtual output remains selected until you choose another output in Sound Settings.

## Build and test

`swift build` and `swift test` work from this folder. Requires macOS 14.2 or newer and a Swift 6 toolchain. The release script builds the universal audio driver from the vendored source and creates an ad hoc signed app at `sound-scroller/SoundScroller.app`.

An ad hoc signature changes after every rebuild, so macOS may show old privacy switches as enabled while denying the new build. If that happens, remove and re-add the installed app in Input Monitoring and Device Control and Data Access. For stable permissions across updates, set `SOUND_SCROLLER_SIGN_IDENTITY` to an installed Apple Development or Developer ID signing identity when running `./scripts/build-app.sh`.

The bundled driver is an ad hoc signed legacy Audio Server Plug-in. macOS must accept it before it appears as an output; Sound Scroller does not disable or bypass macOS security. The app can use a muted Core Audio global tap and private aggregate as a fallback when the virtual driver is unavailable. Audio forwarding, native popup behavior, and the wheel need direct validation on the target Mac; an app compile alone cannot verify them.
