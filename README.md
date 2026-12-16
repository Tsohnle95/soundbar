# Soundbar

I built a volume mixer for macOS because I wanted to turn my instructors way down on Microsoft Teams.

I was studying full-stack development at NAIT and sometimes I’d already figured out what we were going over. I wanted to stay in the meeting and work ahead. On Windows I’d just open the volume mixer and turn Teams down. I went looking for that same slider on my Mac and ended up making it myself.

<p align="center">
  <img src="https://raw.githubusercontent.com/Tsohnle95/Tsohnle95.github.io/4922ea363ea03eb77daa3893b7085c0b9ab3a6b3/img/soundbar.png" width="460" alt="Soundbar menu with Music at 80%, Chrome at 40%, Safari at 65% and QuickTime muted">
</p>

## How I use it

Click the speaker in the menu bar and you’ll see the apps playing audio. Drag an app’s slider or click its speaker to mute it. When you unmute it, the volume goes right back to where you left it.

The slider at the top controls everything together. You can switch outputs there too. I can still use the volume wheel on my Corsair keyboard for the whole mix.

One thing I didn’t expect was how many different processes a browser can have playing audio. I have no idea which one is playing the video I’m watching, so I grouped them together. Chrome gets one slider.

## Run it on your Mac

The mixer needs **macOS 14.2 or later** and a Swift 6 toolchain to build. From the root of the repo, run

```sh
make apps
open soundbar/Soundbar.app
```

Allow **System Audio** in **System Settings → Privacy & Security → Screen & System Audio Recording**, then relaunch Soundbar. Move the app to Applications if you want to keep it there.

Some USB interfaces won’t let macOS change their volume. I added an optional virtual output for those. You can skip the driver if your volume keys already work with your output.

[Setup and USB audio instructions](soundbar/README.md) · [How I built Soundbar](https://tsohnle95.github.io/soundbar.html)
