# Proxy Audio Device source

This directory vendors the source for [Proxy Audio Device](https://github.com/briankendall/proxy-audio-device), tag `v1.1.0b1` (commit `4e07382`). The upstream source is released under the Unlicense; Apple CoreAudio utility files retain their individual license notices.

Sound Scroller makes these local changes:

- Removes an unconditional early `return false` in `ProxyAudioDevice::HasControlProperty`. The early return hid every control, including the volume controls the virtual output needs.
- Uses `delete[]` for the character array in `CFStringToStdString`.
- Starts the proxy output at 100% instead of muted; Sound Scroller then restores its saved volume when it connects.
- Converts the driver's dB attenuation to sample amplitude with `20 * log10(amplitude)`, avoiding twice the intended attenuation.
- Matches the configured target UID in global scope, consistent with Core Audio's device-wide UID property and the UID read by the shared `AudioDevice` helper.

The audio driver is compiled from this source by `scripts/build-audio-driver.sh`. Its installation requires administrator access because macOS loads HAL drivers from `/Library/Audio/Plug-Ins/HAL`.
