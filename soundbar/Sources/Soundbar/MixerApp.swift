import SwiftUI
import SoundbarCore
import AppKit

@main
struct SoundbarApp: App {
    @StateObject private var engineHolder = EngineHolder()

    var body: some Scene {
        MenuBarExtra("Soundbar", systemImage: "speaker.wave.2.fill") {
            MixerView(holder: engineHolder, keyboard: engineHolder.keyboard)
                .frame(width: 340)
                // macOS 26+ gives MenuBarExtra windows a transparent glass
                // backdrop. Without an explicit background, a bright wallpaper
                // shows through and makes the controls hard to read.
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .menuBarExtraStyle(.window)
    }
}

/// Holds the engine + keyboard input as ObservableObjects so SwiftUI refreshes on
/// audio changes. Bundled app defaults to real taps. Set `SOUNDBAR_ENGINE=mock|detector`
/// to override for dev.
@MainActor
final class EngineHolder: ObservableObject {
    let engine: any AudioEngine
    let keyboard: KeyboardController

    init() {
        let mode = ProcessInfo.processInfo.environment["SOUNDBAR_ENGINE"]?.lowercased() ?? "tap"
        let engine: any AudioEngine
        switch mode {
        case "mock":
            engine = MockEngine()
        case "detector":
            engine = DetectorEngine()
        default:
            engine = TapEngine()
        }
        self.engine = engine
        // Start the engine first so the virtual output is selected before the
        // keyboard layer derives its native-vs-software volume mode.
        engine.start()
        keyboard = KeyboardController(engine: engine)
        engine.onChange = { [weak self] in self?.objectWillChange.send() }
    }
    deinit {
        // Engine stop needs MainActor; best-effort (app is terminating anyway).
    }
}
