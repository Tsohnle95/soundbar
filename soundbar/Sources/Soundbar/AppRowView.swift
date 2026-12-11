import SwiftUI
import SoundbarCore
import AppKit

struct AppRowView: View {
    var app: AppAudioInfo
    var engine: any AudioEngine

    var body: some View {
        HStack(spacing: MixerLayout.gap) {
            appIcon
                .frame(width: MixerLayout.leadingIcon, height: MixerLayout.leadingIcon)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.appName)
                    .font(.callout)
                    .lineLimit(1)
                Slider(value: Binding(
                    get: { app.isMuted ? 0 : app.volume },
                    set: { engine.setVolume($0, for: app.key) }
                ), in: 0...1)
                .disabled(app.isMuted)
            }
            // 100% is the output's ceiling; the row can never show a boost.
            Text("\(percent)%")
                .font(.caption.monospacedDigit())
                .frame(width: MixerLayout.percent, alignment: .trailing)
            Button {
                engine.setMuted(!app.isMuted, for: app.key)
            } label: {
                Image(systemName: app.isMuted ? "speaker.slash.fill" : "speaker.fill")
            }
            .buttonStyle(.plain)
            .frame(width: MixerLayout.mute)
        }
        .opacity(app.isMuted ? 0.6 : 1.0)
    }

    private var percent: Int { Int((app.volume * 100).rounded()) }

    @ViewBuilder
    private var appIcon: some View {
        if let bid = app.bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
        } else if let pid = app.pids.first, let running = NSRunningApplication(processIdentifier: pid) {
            Image(nsImage: running.icon ?? NSImage())
                .resizable()
        } else {
            Image(systemName: "app.fill")
                .resizable()
        }
    }
}
