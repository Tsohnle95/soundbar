.PHONY: build test apps run-mock run-detector run-tap clean

build:
	cd soundbar && swift build
	cd sound-scroller && swift build

test:
	cd soundbar && swift test
	cd sound-scroller && swift test

apps:
	cd soundbar && ./scripts/build-app.sh
	cd sound-scroller && ./scripts/build-app.sh

run-mock:
	cd soundbar && SOUNDBAR_ENGINE=mock swift run Soundbar

run-detector:
	cd soundbar && SOUNDBAR_ENGINE=detector swift run Soundbar

run-tap:
	cd soundbar && SOUNDBAR_ENGINE=tap swift run Soundbar

clean:
	cd soundbar && swift package clean
	cd sound-scroller && swift package clean
