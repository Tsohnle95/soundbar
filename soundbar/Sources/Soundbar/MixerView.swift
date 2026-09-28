import SwiftUI
import SoundbarCore
import AppKit

struct MixerView: View {
    @ObservedObject var holder: EngineHolder
    @ObservedObject var keyboard: KeyboardController

    private var engine: any AudioEngine { holder.engine }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if engine.apps.isEmpty {
                Text("No apps making sound right now.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(engine.apps) { app in
                    AppRowView(app: app, engine: engine)
                }
            }
            if let err = engine.tapError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(12)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "speaker.wave.2.fill")
                Text("Soundbar").font(.headline)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            Text(outputName)
                .font(.caption)
                .foregroundStyle(.secondary)
            // Total volume (system output). Also driven by the volume keys.
            HStack {
                Button {
                    engine.setMasterVolume(engine.masterVolume > 0 ? 0 : 1.0)
                } label: {
                    Image(systemName: engine.masterVolume == 0 ? "speaker.slash.fill" : "speaker.fill")
                }
                .buttonStyle(.plain)
                Slider(value: Binding(
                    get: { engine.masterVolume },
                    set: { engine.setMasterVolume($0) }
                ), in: 0...1)
                Text("\(Int((engine.masterVolume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }
            Text("Use the volume keys or your keyboard's volume wheel.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var outputName: String {
        engine.devices.first(where: { $0.isDefault })?.name ?? "No output"
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Refresh") { engine.refresh() }
                    .font(.caption)
                Spacer()
                Text("per-app volume")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !engine.audioSupportInstalled {
                Text("Total volume on this output needs the bundled audio support. See the README's install step.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !keyboard.inputReady {
                Button("Allow keyboard volume control") { keyboard.requestKeyboardPermission() }
                    .font(.caption)
            }
            Text(keyboard.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
