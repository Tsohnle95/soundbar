import SwiftUI
import SoundbarCore
import AppKit
import CoreAudio

/// Column widths shared by the total-volume row and the per-app rows. Using the
/// same leading icon, percent, and mute columns makes every slider start and
/// end at the same x, so the total slider no longer looks longer than the
/// per-app ones.
enum MixerLayout {
    static let leadingIcon: CGFloat = 24
    static let percent: CGFloat = 44
    static let mute: CGFloat = 16
    static let gap: CGFloat = 8
}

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
            if hasFooter {
                Divider()
                footer
            }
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
            outputPicker
            // Total volume (system output). Also driven by the volume keys.
            HStack(spacing: MixerLayout.gap) {
                Button {
                    engine.setMasterVolume(engine.masterVolume > 0 ? 0 : 1.0)
                } label: {
                    Image(systemName: engine.masterVolume == 0 ? "speaker.slash.fill" : "speaker.fill")
                }
                .buttonStyle(.plain)
                .frame(width: MixerLayout.leadingIcon)
                Slider(value: Binding(
                    get: { engine.masterVolume },
                    set: { engine.setMasterVolume($0) }
                ), in: 0...1)
                Text("\(Int((engine.masterVolume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: MixerLayout.percent, alignment: .trailing)
                // Reserve the app rows' mute column so the total slider ends
                // at the same x as the per-app sliders.
                Color.clear
                    .frame(width: MixerLayout.mute, height: MixerLayout.mute)
            }
            Text("Use the volume keys or your keyboard's volume wheel.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// Manual output picker. The app never changes the default output on its
    /// own; picking the Soundbar virtual output selects the volume-controlled
    /// stage, any other device routes straight to it.
    private var outputPicker: some View {
        Picker("Output", selection: Binding(
            get: { engine.devices.first(where: { $0.isDefault })?.id ?? kAudioObjectUnknown },
            set: { id in
                if let device = engine.devices.first(where: { $0.id == id }) {
                    engine.selectOutputDevice(device)
                }
            }
        )) {
            ForEach(engine.devices) { device in
                Text(device.name).tag(device.id)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .font(.caption)
    }

    /// The footer is only present when it has something actionable to say.
    private var hasFooter: Bool {
        audioSupportHint != nil || outputVolumeHint != nil
            || keyboard.needsInputMonitoring || keyboard.status != nil
    }

    private var audioSupportHint: String? {
        guard !engine.audioSupportInstalled else { return nil }
        return "Total volume on this output needs the bundled audio support. See the README's install step."
    }

    private var outputVolumeHint: String? {
        guard let current = engine.devices.first(where: { $0.isDefault }),
              !current.hasSettableVolume,
              let proxy = engine.devices.first(where: { $0.uid == ProxyOutput.deviceUID })
        else { return nil }
        return "\(current.name) has no system volume. Choose \(proxy.name) above for volume keys and the wheel."
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let hint = audioSupportHint ?? outputVolumeHint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if keyboard.needsInputMonitoring {
                Button("Allow keyboard volume control") { keyboard.requestKeyboardPermission() }
                    .font(.caption)
            }
            if let status = keyboard.status {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
