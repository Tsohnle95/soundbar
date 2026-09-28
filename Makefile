.PHONY: build test apps run-mock run-detector run-tap clean

build:
	cd soundbar && swift build

test:
	cd soundbar && swift test

# Packages Soundbar.app with the per-app mixer, total volume, keyboard input,
# and the bundled (optional) Proxy Audio Device installer.
apps:
	cd soundbar && ./scripts/build-app.sh

run-mock:
	cd soundbar && SOUNDBAR_ENGINE=mock swift run Soundbar

run-detector:
	cd soundbar && SOUNDBAR_ENGINE=detector swift run Soundbar

run-tap:
	cd soundbar && SOUNDBAR_ENGINE=tap swift run Soundbar

clean:
	cd soundbar && swift package clean
