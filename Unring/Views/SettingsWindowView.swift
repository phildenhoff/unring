import SwiftUI
import UniformTypeIdentifiers

struct SettingsWindowView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: Tab = .monitor

    enum Tab: String, CaseIterable, Identifiable {
        case monitor = "Monitor"
        case calibration = "Calibrate"
        case ambient = "Rain & Sounds"
        case analytics = "Analytics"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .monitor: return "waveform.path.ecg"
            case .calibration: return "tuningfork"
            case .ambient: return "cloud.rain.fill"
            case .analytics: return "chart.bar.xaxis"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Explicit labeled tab bar (clear text + icons instead of icon-only glass pill)
            HStack(spacing: 6) {
                ForEach(Tab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.icon)
                                .font(.subheadline)
                            Text(tab.rawValue)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(isSelected ? Color.teal : Color.primary.opacity(0.8))
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.teal.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.03))

            Divider()

            Group {
                switch selectedTab {
                case .monitor:
                    monitorTab
                case .calibration:
                    CalibrationWizardView()
                case .ambient:
                    ambientTab
                case .analytics:
                    analyticsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 500)
        .onAppear {
            appState.refreshAnalytics()
        }
    }

    // MARK: - Tab 1: Live Monitor & Ear Controls

    private var monitorTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Pre / Post Spectrum")
                        .font(.headline)
                    Text("\(appState.outputDeviceName) · \(Int(appState.sampleRate)) Hz · 6th-Order Butterworth Notch")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Notch Active", isOn: $appState.notchEnabled)
                    .toggleStyle(.switch)
            }

            LiveSpectrumVisualizerView(
                spectrum: appState.spectrumModel,
                leftFreqHz: appState.leftFreqHz,
                leftEnabled: appState.leftEnabled,
                rightFreqHz: appState.rightFreqHz,
                rightEnabled: appState.rightEnabled,
                linkEars: appState.linkEars,
                widthPreset: appState.notchWidth,
                notchEnabled: appState.notchEnabled
            )

            HStack {
                Picker("Notch Width", selection: $appState.notchWidth) {
                    ForEach(NotchWidthPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Spacer()

                Toggle("Link Left & Right Ears", isOn: $appState.linkEars)
            }

            Divider()

            if appState.linkEars {
                earControlRow(
                    title: "Both Ears",
                    freq: $appState.leftFreqHz,
                    enabled: $appState.leftEnabled,
                    earKey: "both"
                )
            } else {
                VStack(spacing: 12) {
                    earControlRow(
                        title: "Left Ear",
                        freq: $appState.leftFreqHz,
                        enabled: $appState.leftEnabled,
                        earKey: "left"
                    )
                    earControlRow(
                        title: "Right Ear",
                        freq: $appState.rightFreqHz,
                        enabled: $appState.rightEnabled,
                        earKey: "right"
                    )
                }
            }

            Spacer()
        }
        .padding(18)
    }

    private func earControlRow(
        title: String,
        freq: Binding<Double>,
        enabled: Binding<Bool>,
        earKey: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(title, isOn: enabled)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                TextField("Hz", value: freq, format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 82)
                    .onSubmit {
                        freq.wrappedValue = min(max(freq.wrappedValue, 150), 16_000)
                        appState.logFrequencyCommit(ear: earKey, freqHz: freq.wrappedValue)
                    }
                Text("Hz")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: Binding(
                    get: { log(max(freq.wrappedValue, 150)) },
                    set: { freq.wrappedValue = exp($0).rounded() }
                ),
                in: log(150.0)...log(16_000.0)
            ) { editing in
                if !editing {
                    appState.logFrequencyCommit(ear: earKey, freqHz: freq.wrappedValue)
                }
            }
            .disabled(!enabled.wrappedValue)
        }
    }

    // MARK: - Tab 3: Rain & Ambient Sounds

    private var ambientTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("High-Resolution Rain Sample")
                    .font(.headline)
                Text("Drop or select any stereo WAV, FLAC, CAF, or M4A rain recording. Unring resamples it to match your DAC/headphones and loops it seamlessly using an equal-power crossfade in Rust.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = appState.rainFileName, appState.isRainLoaded {
                            Label(name, systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.teal)
                                .font(.subheadline.weight(.medium))
                            Text(String(format: "Loaded · %.1fs loop with 2.5s equal-power crossfade", appState.rainDurationSeconds))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Label("No rain audio file loaded yet", systemImage: "cloud.rain")
                                .foregroundStyle(.secondary)
                            Text("Click \"Choose Rain File…\" or drag a file here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Choose Rain File…") {
                        appState.pickAndLoadRainFile()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                }
                .padding(14)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                )
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    guard let provider = providers.first else { return false }
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        Task { @MainActor in
                            appState.importAndLoadRainFile(from: url)
                        }
                    }
                    return true
                }

                if let err = appState.rainLoadError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Text("Sound Mixer (Layer Rain + Noise Independently)")
                    .font(.headline)

                HStack {
                    Label("Rain & Thunder", systemImage: "cloud.rain.fill")
                        .font(.subheadline)
                        .frame(width: 130, alignment: .leading)
                    Slider(value: $appState.rainGain, in: 0.0...1.0)
                    Text(appState.rainGain > 0.01 ? "\(Int(appState.rainGain * 100))%" : "Off")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }

                HStack {
                    Label("Noise Type", systemImage: "waveform")
                        .font(.subheadline)
                        .frame(width: 130, alignment: .leading)
                    Picker("Noise Type", selection: $appState.noiseMode) {
                        ForEach(NoiseMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                HStack {
                    Text("Noise Volume")
                        .font(.subheadline)
                        .frame(width: 130, alignment: .leading)
                    Slider(value: $appState.noiseGain, in: 0.0...1.0)
                        .disabled(appState.noiseMode == .off)
                    Text(appState.noiseMode != .off ? "\(Int(appState.noiseGain * 100))%" : "Off")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }

                Toggle("Tune Pink / Brown / White noise near tinnitus pitch (bandpass-focused)", isOn: $appState.focusNoiseAtPitch)
                    .font(.subheadline)

                Toggle("Apply notch filter to Rain & Noise (recommended for TMNMT)", isOn: $appState.notchAmbient)
                    .font(.subheadline)
            }

            Spacer()
        }
        .padding(18)
    }

    // MARK: - Tab 4: Analytics & SQLite DB

    private var analyticsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening Analytics & Event Log")
                        .font(.headline)
                    Text("Stored locally in SQLite (WAL mode) with 10s active-audio heartbeats.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reveal events.sqlite") {
                    appState.revealDatabaseInFinder()
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 12) {
                statCard(
                    title: "Today Active",
                    value: formatDuration(appState.summary.todayActiveSeconds),
                    subtitle: "Goal: \(appState.dailyGoalMinutes)m"
                )
                statCard(
                    title: "Today System Audio",
                    value: formatDuration(appState.summary.todaySystemSeconds),
                    subtitle: "Non-silent playback"
                )
                statCard(
                    title: "Today Ambient",
                    value: formatDuration(appState.summary.todayAmbientSeconds),
                    subtitle: "Rain / Noise"
                )
                statCard(
                    title: "7-Day Active",
                    value: formatDuration(appState.summary.sevenDayActiveSeconds),
                    subtitle: "\(appState.summary.totalEventsLogged) events"
                )
            }

            HStack {
                Text("Daily Listening Goal:")
                    .font(.subheadline)
                Stepper("\(appState.dailyGoalMinutes) minutes", value: $appState.dailyGoalMinutes, in: 15...240, step: 15)
            }

            Divider()

            Text("Recent Calibrations")
                .font(.headline)

            if appState.recentCalibrations.isEmpty {
                Text("No guided calibrations saved yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List(appState.recentCalibrations) { rec in
                    HStack {
                        Text("\(Int(rec.matchedFreqHz.rounded())) Hz")
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.teal)
                        Text(rec.ear)
                            .foregroundStyle(.secondary)
                        if rec.octaveChecked {
                            Text("Octave Checked")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text(rec.timestamp, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
            }

            Spacer()
        }
        .padding(18)
    }

    private func statCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let totalMinutes = Int(seconds / 60.0)
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }
}
