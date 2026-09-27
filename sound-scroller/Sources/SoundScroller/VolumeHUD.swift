import AppKit
import SwiftUI

/// Legacy app-owned HUD, retained for optional use. The current controller
/// passes media-key events to macOS and does not present this panel.
@MainActor
final class VolumeHUD {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(level: Float) {
        let size = NSSize(width: 228, height: 100)
        if panel == nil {
            let window = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .floating
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.hasShadow = true
            panel = window
        }
        guard let panel else { return }
        panel.contentView = NSHostingView(rootView: VolumeHUDView(level: level))
        // AppKit orders the menu-bar display first; keep the replacement HUD
        // there instead of following whichever extended display is active.
        if let screen = NSScreen.screens.first {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 100))
        }
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak panel] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
    }
}

private struct VolumeHUDView: View {
    let level: Float

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 27, weight: .medium))
            HStack(spacing: 8) {
                ProgressView(value: Double(level), total: 1)
                    .tint(.primary)
                Text("\(Int((level * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .padding(18)
        .frame(width: 228, height: 100)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}
