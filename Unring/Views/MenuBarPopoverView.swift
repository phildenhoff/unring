import SwiftUI

struct MenuBarPopoverView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            // Header + Master Toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unring")
                        .font(.system(.headline, design: .rounded))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(statusLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $appState.notchEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            // Notch Target Card
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notch")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if appState.linkEars {
                        Text("\(Int(appState.leftFreqHz)) Hz")
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                    } else {
                        Text("L \(appState.leftEnabled ? "\(Int(appState.leftFreqHz))" : "–") · R \(appState.rightEnabled ? "\(Int(appState.rightFreqHz))" : "–")")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                    }
                }

                Spacer(minLength: 4)

                Picker("Width", selection: $appState.notchWidth) {
                    ForEach(NotchWidthPreset.allCases) { preset in
                        Text(preset.shortLabel).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Layered Sound Mixer: Rain & Thunder + Noise
            VStack(alignment: .leading, spacing: 10) {
                // Layer 1: Rain & Thunder
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("Rain & Thunder", systemImage: "cloud.rain.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appState.rainGain > 0.01 ? .teal : .secondary)
                        Spacer()
                        Text(appState.rainGain > 0.01 ? "\(Int(appState.rainGain * 100))%" : "Off")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                    Slider(value: $appState.rainGain, in: 0.0...1.0)
                        .controlSize(.small)
                }

                // Layer 2: Noise (Pink / Brown / White)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Noise", systemImage: "waveform")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appState.noiseMode != .off ? .teal : .secondary)
                        Spacer()
                        Text(appState.noiseMode != .off ? "\(Int(appState.noiseGain * 100))%" : "Off")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }

                    Picker("Noise", selection: $appState.noiseMode) {
                        ForEach(NoiseMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Slider(value: $appState.noiseGain, in: 0.0...1.0)
                        .controlSize(.small)
                        .disabled(appState.noiseMode == .off)
                        .opacity(appState.noiseMode == .off ? 0.35 : 1.0)

                    Toggle("Tune noise near \(Int(appState.leftFreqHz)) Hz", isOn: $appState.focusNoiseAtPitch)
                        .font(.caption)
                        .controlSize(.small)
                        .disabled(appState.noiseMode == .off)
                        .opacity(appState.noiseMode == .off ? 0.45 : 1.0)
                }
            }

            // Today's Progress
            VStack(alignment: .leading, spacing: 5) {
                let goalSec = Double(max(appState.dailyGoalMinutes, 1) * 60)
                let progress = min(appState.summary.todayActiveSeconds / goalSec, 1.0)
                HStack {
                    Text("Today")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(appState.summary.todayActiveSeconds / 60.0))m / \(appState.dailyGoalMinutes)m")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.teal)
                }
                ProgressView(value: progress)
                    .tint(.teal)
            }

            Divider()

            // Footer
            HStack(spacing: 10) {
                Button {
                    SettingsWindowController.shared.open(appState: appState)
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Toggle("At Login", isOn: Binding(
                    get: { appState.launchAtLogin },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                .font(.caption)
                .controlSize(.small)

                Button("Quit") {
                    appState.audioEngine.stop()
                    NSApp.terminate(nil)
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
        .fixedSize(horizontal: true, vertical: true)
        .transaction { $0.animation = nil }
    }

    private var statusLine: String {
        switch appState.engineMode {
        case .tapAndOutput:
            return "\(appState.outputDeviceName) · \(Int(appState.sampleRate / 1000)) kHz"
        case .outputOnly:
            return "Bypassed · \(appState.outputDeviceName)"
        case .error(let msg):
            return msg
        case .stopped:
            return "Idle · \(appState.outputDeviceName)"
        }
    }

    private var statusColor: Color {
        switch appState.engineMode {
        case .tapAndOutput: return .teal
        case .error: return .orange
        default: return .secondary.opacity(0.5)
        }
    }
}
