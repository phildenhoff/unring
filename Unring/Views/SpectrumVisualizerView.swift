import SwiftUI

/// Isolated 30 FPS FFT model observed ONLY by `LiveSpectrumVisualizerView` so high-frequency
/// UI updates never invalidate root `AppState` or `MenuBarExtra`.
@MainActor
final class SpectrumModel: ObservableObject {
    static let binCount = 96
    @Published var preDB: [Float] = Array(repeating: -100, count: SpectrumModel.binCount)
    @Published var postDB: [Float] = Array(repeating: -100, count: SpectrumModel.binCount)

    private let dsp: UnringDSPBridge
    private var timer: Timer?

    init(dsp: UnringDSPBridge) {
        self.dsp = dsp
    }

    func start() {
        guard timer == nil else { return }
        dsp.setSpectrumEnabled(true)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var pre = self.preDB
                var post = self.postDB
                if self.dsp.getSpectrum(preDB: &pre, postDB: &post, minHz: 60, maxHz: 18_000) {
                    self.preDB = pre
                    self.postDB = post
                }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        dsp.setSpectrumEnabled(false)
    }

    deinit {
        timer?.invalidate()
        dsp.setSpectrumEnabled(false)
    }
}

/// Leaf view observing `SpectrumModel` directly.
struct LiveSpectrumVisualizerView: View {
    @ObservedObject var spectrum: SpectrumModel
    let leftFreqHz: Double
    let leftEnabled: Bool
    let rightFreqHz: Double
    let rightEnabled: Bool
    let linkEars: Bool
    let widthPreset: NotchWidthPreset
    let notchEnabled: Bool

    var body: some View {
        SpectrumVisualizerView(
            preDB: spectrum.preDB,
            postDB: spectrum.postDB,
            leftFreqHz: leftFreqHz,
            leftEnabled: leftEnabled,
            rightFreqHz: rightFreqHz,
            rightEnabled: rightEnabled,
            linkEars: linkEars,
            widthPreset: widthPreset,
            notchEnabled: notchEnabled
        )
        .onAppear { spectrum.start() }
        .onDisappear { spectrum.stop() }
    }
}

/// Live Pre/Post FFT spectrum visualizer on a logarithmic frequency axis (60 Hz – 18 kHz),
/// overlaying the exact Butterworth notch band(s) so you can verify only the target band is cut.
struct SpectrumVisualizerView: View {
    let preDB: [Float]
    let postDB: [Float]
    let leftFreqHz: Double
    let leftEnabled: Bool
    let rightFreqHz: Double
    let rightEnabled: Bool
    let linkEars: Bool
    let widthPreset: NotchWidthPreset
    let notchEnabled: Bool

    private let minHz: Double = 60
    private let maxHz: Double = 18_000
    private let minDB: Double = -96
    private let maxDB: Double = 0
    private let gridFreqs: [Double] = [100, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Canvas { context, size in
                    drawBackgroundAndGrid(context: context, size: size)
                    if notchEnabled {
                        drawNotchRegions(context: context, size: size)
                    }
                    drawSpectrumCurve(
                        context: context,
                        size: size,
                        bins: preDB,
                        strokeColor: Color.secondary.opacity(0.55),
                        fillGradient: Gradient(colors: [
                            Color.secondary.opacity(0.16),
                            Color.secondary.opacity(0.02),
                        ]),
                        lineWidth: 1.2
                    )
                    drawSpectrumCurve(
                        context: context,
                        size: size,
                        bins: postDB,
                        strokeColor: notchEnabled ? Color.teal : Color.accentColor,
                        fillGradient: Gradient(colors: [
                            (notchEnabled ? Color.teal : Color.accentColor).opacity(0.32),
                            (notchEnabled ? Color.teal : Color.accentColor).opacity(0.03),
                        ]),
                        lineWidth: 1.8
                    )
                }
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )

                // Legend pill
                HStack(spacing: 10) {
                    legendDot(color: Color.secondary.opacity(0.7), label: "Pre")
                    legendDot(color: notchEnabled ? .teal : .accentColor, label: "Post")
                    if notchEnabled {
                        legendDot(color: .orange.opacity(0.85), label: "Notch")
                    }
                }
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(8)
            }

            // Frequency axis labels
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(gridFreqs, id: \.self) { freq in
                        let x = xPosition(for: freq, width: geo.size.width)
                        Text(formatHz(freq))
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .position(x: x, y: 6)
                    }
                }
            }
            .frame(height: 14)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).foregroundStyle(.secondary)
        }
    }

    private func xPosition(for freqHz: Double, width: CGFloat) -> CGFloat {
        let clamped = min(max(freqHz, minHz), maxHz)
        let norm = (log(clamped) - log(minHz)) / (log(maxHz) - log(minHz))
        return CGFloat(norm) * width
    }

    private func yPosition(for db: Float, height: CGFloat) -> CGFloat {
        let clamped = min(max(Double(db), minDB), maxDB)
        let norm = (clamped - minDB) / (maxDB - minDB)
        return height * (1.0 - CGFloat(norm))
    }

    private func drawBackgroundAndGrid(context: GraphicsContext, size: CGSize) {
        let bgRect = CGRect(origin: .zero, size: size)
        context.fill(Path(bgRect), with: .color(Color.black.opacity(0.22)))

        // Horizontal dB lines (-24, -48, -72)
        for db in [-24.0, -48.0, -72.0] {
            let y = yPosition(for: Float(db), height: size.height)
            var p = Path()
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(p, with: .color(Color.primary.opacity(0.08)), lineWidth: 0.75)
        }

        // Vertical log-frequency grid lines
        for freq in gridFreqs {
            let x = xPosition(for: freq, width: size.width)
            var p = Path()
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(p, with: .color(Color.primary.opacity(0.08)), lineWidth: 0.75)
        }
    }

    private func drawNotchRegions(context: GraphicsContext, size: CGSize) {
        let halfFactor = pow(2.0, widthPreset.octaves * 0.5)

        if linkEars {
            if leftEnabled {
                drawBand(
                    context: context,
                    size: size,
                    center: leftFreqHz,
                    halfFactor: halfFactor,
                    color: .orange
                )
            }
        } else {
            if leftEnabled {
                drawBand(
                    context: context,
                    size: size,
                    center: leftFreqHz,
                    halfFactor: halfFactor,
                    color: .orange
                )
            }
            if rightEnabled {
                drawBand(
                    context: context,
                    size: size,
                    center: rightFreqHz,
                    halfFactor: halfFactor,
                    color: .pink
                )
            }
        }
    }

    private func drawBand(
        context: GraphicsContext,
        size: CGSize,
        center: Double,
        halfFactor: Double,
        color: Color
    ) {
        let x1 = xPosition(for: center / halfFactor, width: size.width)
        let x2 = xPosition(for: center * halfFactor, width: size.width)
        let xc = xPosition(for: center, width: size.width)

        let rect = CGRect(x: x1, y: 0, width: max(x2 - x1, 2), height: size.height)
        context.fill(Path(rect), with: .color(color.opacity(0.16)))

        var centerLine = Path()
        centerLine.move(to: CGPoint(x: xc, y: 0))
        centerLine.addLine(to: CGPoint(x: xc, y: size.height))
        context.stroke(
            centerLine,
            with: .color(color.opacity(0.75)),
            style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
        )
    }

    private func drawSpectrumCurve(
        context: GraphicsContext,
        size: CGSize,
        bins: [Float],
        strokeColor: Color,
        fillGradient: Gradient,
        lineWidth: CGFloat
    ) {
        guard bins.count > 1 else { return }
        var linePath = Path()
        var fillPath = Path()

        for i in 0..<bins.count {
            let x = CGFloat(i) / CGFloat(bins.count - 1) * size.width
            let y = yPosition(for: bins[i], height: size.height)
            let pt = CGPoint(x: x, y: y)
            if i == 0 {
                linePath.move(to: pt)
                fillPath.move(to: CGPoint(x: x, y: size.height))
                fillPath.addLine(to: pt)
            } else {
                linePath.addLine(to: pt)
                fillPath.addLine(to: pt)
            }
        }

        fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
        fillPath.closeSubpath()

        context.fill(
            fillPath,
            with: .linearGradient(
                fillGradient,
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        context.stroke(linePath, with: .color(strokeColor), lineWidth: lineWidth)
    }

    private func formatHz(_ freq: Double) -> String {
        if freq >= 1_000 {
            let k = freq / 1_000
            return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return "\(Int(freq))"
    }
}
