import SwiftUI

/// Guided 5-step clinical tinnitus pitch-matching wizard:
/// 1. Ear & Safe Volume -> 2. Coarse Range -> 3. Log Binary-Search Narrowing ->
/// 4. Fine-Tune & Octave-Confusion Check (0.5x / 1x / 2x) -> 5. Confirm & Save.
struct CalibrationWizardView: View {
    @EnvironmentObject var appState: AppState

    enum Step: Int, CaseIterable {
        case setup = 0
        case coarseRange = 1
        case binarySearch = 2
        case fineAndOctave = 3
        case summary = 4

        var title: String {
            switch self {
            case .setup: return "1. Ear & Safe Volume"
            case .coarseRange: return "2. Ballpark Pitch"
            case .binarySearch: return "3. Narrow It Down"
            case .fineAndOctave: return "4. Fine-Tune & Octave Check"
            case .summary: return "5. Confirm & Apply"
            }
        }
    }

    struct CoarseBand: Identifiable {
        let id: String
        let name: String
        let subtitle: String
        let lowHz: Double
        let highHz: Double
        var midHz: Double { sqrt(lowHz * highHz) }
    }

    private let coarseBands: [CoarseBand] = [
        CoarseBand(id: "low", name: "Low Hum", subtitle: "250 – 1,200 Hz", lowHz: 250, highHz: 1_200),
        CoarseBand(id: "mid", name: "Mid Tone", subtitle: "1,000 – 3,500 Hz", lowHz: 1_000, highHz: 3_500),
        CoarseBand(id: "high", name: "High Ringing", subtitle: "3,000 – 8,000 Hz", lowHz: 3_000, highHz: 8_000),
        CoarseBand(id: "vhigh", name: "Ultra-High Hiss/Tone", subtitle: "7,000 – 14,500 Hz", lowHz: 7_000, highHz: 14_500),
    ]

    @State private var step: Step = .setup
    @State private var targetEar: EarTarget = .both
    @State private var toneGain: Double = 0.08
    @State private var tonePlaying: Bool = false

    @State private var lowBoundHz: Double = 3_000
    @State private var highBoundHz: Double = 8_000
    @State private var currentFreqHz: Double = 5_000
    @State private var history: [(low: Double, high: Double, freq: Double, choice: String)] = []

    @State private var octavePreviewMultiplier: Double = 1.0
    @State private var octaveChecked: Bool = false
    @State private var savedConfirmation: Bool = false

    private var activePlaybackFreq: Double {
        min(max(currentFreqHz * octavePreviewMultiplier, 120), 16_500)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Progress header
            HStack {
                Text(step.title)
                    .font(.title3.weight(.semibold))
                Spacer()
                HStack(spacing: 5) {
                    ForEach(Step.allCases, id: \.rawValue) { s in
                        Capsule()
                            .fill(s.rawValue <= step.rawValue ? Color.teal : Color.primary.opacity(0.15))
                            .frame(width: s == step ? 22 : 10, height: 6)
                            .animation(.easeInOut(duration: 0.2), value: step)
                    }
                }
            }

            Divider()

            Group {
                switch step {
                case .setup:
                    setupStepView
                case .coarseRange:
                    coarseStepView
                case .binarySearch:
                    binarySearchStepView
                case .fineAndOctave:
                    fineAndOctaveStepView
                case .summary:
                    summaryStepView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            // Footer controls
            HStack {
                Button {
                    toggleTone()
                } label: {
                    Label(
                        tonePlaying ? "Mute Test Tone" : "Play Test Tone",
                        systemImage: tonePlaying ? "speaker.wave.2.fill" : "speaker.slash"
                    )
                }
                .buttonStyle(.bordered)
                .tint(tonePlaying ? .teal : .secondary)

                if tonePlaying {
                    Text("\(Int(activePlaybackFreq.rounded())) Hz")
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.teal)
                }

                Spacer()

                if step != .setup {
                    Button("Back") {
                        goBack()
                    }
                }

                if step != .summary {
                    Button("Next") {
                        goNext()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                }
            }
        }
        .padding(18)
        .onDisappear {
            stopTone()
        }
    }

    // MARK: - Step Views

    private var setupStepView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Put on your headphones in a quiet room. We'll narrow down your exact tinnitus pitch step-by-step so the notch filter cuts only that frequency.")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Which ear are you matching?")
                    .font(.headline)
                Picker("Ear", selection: $targetEar) {
                    ForEach(EarTarget.allCases) { ear in
                        Text(ear.label).tag(ear)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: targetEar) { _, _ in syncTone() }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Comfortable Reference Volume")
                        .font(.headline)
                    Spacer()
                    Text("\(Int((toneGain / 0.30) * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $toneGain, in: 0.01...0.25)
                    .onChange(of: toneGain) { _, _ in syncTone() }
                Text("Start low — just loud enough to compare against your ringing. Press \"Play Test Tone\" below to test at 4,000 Hz.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var coarseStepView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tap each range to hear its midpoint, then select the one closest to your ringing:")
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(coarseBands) { band in
                    let isSelected = abs(lowBoundHz - band.lowHz) < 1 && abs(highBoundHz - band.highHz) < 1
                    Button {
                        lowBoundHz = band.lowHz
                        highBoundHz = band.highHz
                        currentFreqHz = band.midHz
                        history.removeAll()
                        tonePlaying = true
                        octavePreviewMultiplier = 1.0
                        syncTone()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(band.name)
                                    .font(.headline)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.teal)
                                }
                            }
                            Text(band.subtitle)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? Color.teal.opacity(0.14) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(isSelected ? Color.teal : Color.primary.opacity(0.1), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var binarySearchStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Listen to the test tone and compare it to your tinnitus:")
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                Text("\(Int(currentFreqHz.rounded())) Hz")
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .foregroundStyle(.teal)
                Text("Current search window: \(Int(lowBoundHz)) Hz – \(Int(highBoundHz)) Hz")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 12) {
                Button {
                    narrowRange(direction: .higher)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                        Text("My ringing is HIGHER")
                            .font(.callout.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                Button {
                    narrowRange(direction: .lower)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title2)
                        Text("My ringing is LOWER")
                            .font(.callout.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
            }

            HStack {
                if !history.isEmpty {
                    Button("Undo Last Step") {
                        undoNarrowStep()
                    }
                    .buttonStyle(.link)
                }
                Spacer()
                Button("It's very close — go to Fine-Tune →") {
                    step = .fineAndOctave
                    octavePreviewMultiplier = 1.0
                    syncTone()
                }
                .buttonStyle(.link)
            }
            .font(.caption)
        }
        .onAppear {
            tonePlaying = true
            octavePreviewMultiplier = 1.0
            syncTone()
        }
    }

    private var fineAndOctaveStepView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Fine-Tune Pitch")
                        .font(.headline)
                    Spacer()
                    Text("\(Int(currentFreqHz.rounded())) Hz")
                        .font(.system(.title3, design: .monospaced).weight(.bold))
                        .foregroundStyle(.teal)
                }

                let sliderMin = max(150.0, currentFreqHz * 0.7)
                let sliderMax = min(16_000.0, currentFreqHz * 1.3)
                Slider(value: $currentFreqHz, in: min(lowBoundHz, sliderMin)...max(highBoundHz, sliderMax))
                    .onChange(of: currentFreqHz) { _, _ in
                        octavePreviewMultiplier = 1.0
                        syncTone()
                    }

                HStack(spacing: 8) {
                    ForEach([-100, -25, -10, 10, 25, 100], id: \.self) { delta in
                        Button(delta > 0 ? "+\(delta)" : "\(delta)") {
                            currentFreqHz = min(max(currentFreqHz + Double(delta), 120), 16_000)
                            octavePreviewMultiplier = 1.0
                            syncTone()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Octave-Confusion Check")
                        .font(.headline)
                    if octaveChecked {
                        Label("Checked", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.teal)
                    }
                }
                Text("It's very common to accidentally match one octave too low or too high. Compare these three and pick whichever sounds identical to your ringing:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    octaveButton(label: "0.5× (Octave Down)", mult: 0.5)
                    octaveButton(label: "1× (Current)", mult: 1.0)
                    octaveButton(label: "2× (Octave Up)", mult: 2.0)
                }

                if octavePreviewMultiplier != 1.0 {
                    Button("Switch my match to \(Int(activePlaybackFreq.rounded())) Hz") {
                        currentFreqHz = activePlaybackFreq
                        octavePreviewMultiplier = 1.0
                        octaveChecked = true
                        syncTone()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }
        }
    }

    private func octaveButton(label: String, mult: Double) -> some View {
        let previewHz = currentFreqHz * mult
        let isValid = previewHz >= 120 && previewHz <= 16_500
        let isActive = abs(octavePreviewMultiplier - mult) < 0.01

        return Button {
            octavePreviewMultiplier = mult
            octaveChecked = true
            tonePlaying = true
            syncTone()
        } label: {
            VStack(spacing: 2) {
                Text(label)
                    .font(.caption.weight(.semibold))
                Text("\(Int(previewHz.rounded())) Hz")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .tint(isActive ? .teal : .secondary)
        .disabled(!isValid)
    }

    private var summaryStepView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Matched Tinnitus Pitch")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(Int(currentFreqHz.rounded())) Hz")
                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                        .foregroundStyle(.teal)
                    Text("(\(targetEar.label))")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }

                if currentFreqHz > 8_000 {
                    Label(
                        "Note: Frequencies above 8 kHz have less energy in normal music; pairing with Rain or Pink/White noise helps drive lateral inhibition.",
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 12) {
                Button {
                    saveCalibration()
                } label: {
                    Label(
                        savedConfirmation ? "Applied & Logged to DB" : "Apply to Notch Filter",
                        systemImage: savedConfirmation ? "checkmark.circle.fill" : "slider.horizontal.3"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)

                Button("Start Over / Calibrate Other Ear") {
                    resetWizard()
                }
                .buttonStyle(.bordered)
            }
        }
        .onAppear {
            stopTone()
        }
    }

    // MARK: - Actions

    private enum Direction { case higher, lower }

    private func narrowRange(direction: Direction) {
        history.append((lowBoundHz, highBoundHz, currentFreqHz, direction == .higher ? "higher" : "lower"))
        switch direction {
        case .higher:
            lowBoundHz = currentFreqHz
        case .lower:
            highBoundHz = currentFreqHz
        }
        // Geometric midpoint (logarithmic pitch perception)
        currentFreqHz = sqrt(lowBoundHz * highBoundHz)
        tonePlaying = true
        syncTone()

        // Auto-advance once window is within ~8% (~1/9 octave)
        if highBoundHz / max(lowBoundHz, 1) < 1.08 {
            step = .fineAndOctave
        }
    }

    private func undoNarrowStep() {
        guard let last = history.popLast() else { return }
        lowBoundHz = last.low
        highBoundHz = last.high
        currentFreqHz = last.freq
        syncTone()
    }

    private func toggleTone() {
        tonePlaying.toggle()
        syncTone()
    }

    private func stopTone() {
        tonePlaying = false
        octavePreviewMultiplier = 1.0
        appState.setCalibrationTone(active: false, freqHz: currentFreqHz, gain: toneGain, ear: targetEar)
    }

    private func syncTone() {
        appState.setCalibrationTone(
            active: tonePlaying,
            freqHz: activePlaybackFreq,
            gain: toneGain,
            ear: targetEar
        )
    }

    private func goNext() {
        if let next = Step(rawValue: step.rawValue + 1) {
            step = next
            if step == .binarySearch {
                currentFreqHz = sqrt(lowBoundHz * highBoundHz)
            }
        }
    }

    private func goBack() {
        if let prev = Step(rawValue: step.rawValue - 1) {
            step = prev
            octavePreviewMultiplier = 1.0
            syncTone()
        }
    }

    private func saveCalibration() {
        let trace: [[String: Any]] = history.map {
            ["low_hz": $0.low, "high_hz": $0.high, "tested_hz": $0.freq, "choice": $0.choice]
        }
        appState.applyCalibrationResult(
            ear: targetEar,
            freqHz: currentFreqHz.rounded(),
            octaveChecked: octaveChecked,
            steps: trace
        )
        savedConfirmation = true
    }

    private func resetWizard() {
        stopTone()
        savedConfirmation = false
        octaveChecked = false
        history.removeAll()
        step = .setup
    }
}
