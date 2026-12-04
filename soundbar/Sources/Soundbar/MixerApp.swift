import AppKit
import Combine
import SoundbarCore
import SwiftUI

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

/// Creates the menu-bar mixer when the app finishes launching.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var holder: EngineHolder?
    private var mixer: MixerPopoverController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let holder = EngineHolder()
        self.holder = holder
        mixer = MixerPopoverController(holder: holder)
    }
}

/// Owns the status item and presents `MixerView` in a plain `NSPopover`.
///
/// Why not `MenuBarExtra(.window)`: on macOS 26 that window keeps the height it
/// was first presented at when the app list shrinks. SwiftUI then centres the
/// shorter content inside the oversized window, and the leftover space above and
/// below the content stays transparent, so the desktop and whatever windows are
/// behind (a browser toolbar, the Finder) show through the middle of the popover.
/// `NSPopover` takes its height from the SwiftUI content's fitting size instead,
/// and is re-fitted whenever the content changes, so the mixer is always exactly
/// as tall as its rows and stays opaque.
@MainActor
final class MixerPopoverController: NSObject, NSPopoverDelegate {
    private let holder: EngineHolder
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let hostingController: NSHostingController<AnyView>
    private var contentObservation: AnyCancellable?
    private var keyboardObservation: AnyCancellable?
    private var resizeScheduled = false

    init(holder: EngineHolder) {
        self.holder = holder
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let root = MixerView(holder: holder, keyboard: holder.keyboard)
            .frame(width: 340)
            // macOS 26 draws popovers with a glass backdrop; without an explicit
            // background a bright wallpaper shows through the controls.
            .background(Color(nsColor: .windowBackgroundColor))
        let controller = NSHostingController(rootView: AnyView(root))
        // `.preferredContentSize` keeps the hosting view's ideal size measurable;
        // with no sizing options `fittingSize` reports zero. The popover is
        // still sized explicitly from `resizeToFit()`.
        controller.sizingOptions = [.preferredContentSize]
        self.hostingController = controller

        super.init()

        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Soundbar")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.setAccessibilityTitle("Soundbar")
        }

        resizeToFit()
        // The app list, hints, and permission state all change the content height.
        contentObservation = holder.objectWillChange.sink { [weak self] _ in
            self?.scheduleResize()
        }
        keyboardObservation = holder.keyboard.objectWillChange.sink { [weak self] _ in
            self?.scheduleResize()
        }
    }

    // MARK: - Presentation

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        resizeToFit()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        button.highlight(true)
    }

    private func closePopover() {
        popover.performClose(nil)
        statusItem.button?.highlight(false)
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
    }

    // MARK: - Sizing

    /// Content changes are published before SwiftUI lays out the new rows, so the
    /// re-fit runs on the next main-queue turn, after the view has been updated.
    private func scheduleResize() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            self.resizeToFit()
        }
    }

    private func resizeToFit() {
        let view = hostingController.view
        view.layoutSubtreeIfNeeded()
        var fit = view.fittingSize
        if fit.width < 1 || fit.height < 1 {
            fit = hostingController.preferredContentSize
        }
        guard fit.width > 1, fit.height > 1 else { return }
        let current = popover.contentSize
        if abs(fit.width - current.width) > 0.5 || abs(fit.height - current.height) > 0.5 {
            popover.contentSize = fit
        }
    }
}
