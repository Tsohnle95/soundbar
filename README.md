# Mac Soundbar

One macOS menu bar app:

| App | Purpose |
| --- | --- |
| [Soundbar](soundbar/README.md) | Per-app volume mixer, total output volume (including keyboard media keys and the Corsair wheel), and an optional virtual output for USB interfaces without a writable hardware volume control |

Run `make build`, `make test`, or `make apps` from this directory. Soundbar is a single independent Swift package and can also be built from its own folder.

The former Sound Scroller app has been merged into Soundbar; keyboard/HID input and the virtual-output total-volume stage now live in the one app.

The repository is hosted at [Tsohnle95/Mac-Soundbar-Media-Scroller](https://github.com/Tsohnle95/Mac-Soundbar-Media-Scroller). GitHub normalizes the requested title into a URL-safe repository name.
