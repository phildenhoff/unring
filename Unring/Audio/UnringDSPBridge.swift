import Foundation

enum NotchWidthPreset: Int, CaseIterable, Identifiable, Codable {
    case halfOctave = 0
    case oneOctave = 1

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .halfOctave: return "½ Octave"
        case .oneOctave: return "1 Octave"
        }
    }

    var shortLabel: String {
        switch self {
        case .halfOctave: return "½ Oct"
        case .oneOctave: return "1 Oct"
        }
    }

    var octaves: Double {
        switch self {
        case .halfOctave: return 0.5
        case .oneOctave: return 1.0
        }
    }

    var cValue: UnringNotchWidth {
        switch self {
        case .halfOctave: return UNRING_WIDTH_HALF_OCTAVE
        case .oneOctave: return UNRING_WIDTH_ONE_OCTAVE
        }
    }
}

enum NoiseMode: Int, CaseIterable, Identifiable, Codable {
    case off = 0
    case pink = 1
    case brown = 2
    case white = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .pink: return "Pink"
        case .brown: return "Brown"
        case .white: return "White"
        }
    }

    var icon: String {
        switch self {
        case .off: return "speaker.slash"
        case .pink: return "waveform.path"
        case .brown: return "waveform"
        case .white: return "sparkles"
        }
    }

    var cValue: UnringNoiseMode {
        switch self {
        case .off: return UNRING_NOISE_OFF
        case .pink: return UNRING_NOISE_PINK
        case .brown: return UNRING_NOISE_BROWN
        case .white: return UNRING_NOISE_WHITE
        }
    }
}

enum EarTarget: Int, CaseIterable, Identifiable, Codable {
    case both = 0
    case left = 1
    case right = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .both: return "Both Ears"
        case .left: return "Left Ear"
        case .right: return "Right Ear"
        }
    }

    var cValue: UnringEarTarget {
        switch self {
        case .both: return UNRING_EAR_BOTH
        case .left: return UNRING_EAR_LEFT
        case .right: return UNRING_EAR_RIGHT
        }
    }
}

/// Safe Swift wrapper around the Rust `UnringEngine` FFI handle.
final class UnringDSPBridge: @unchecked Sendable {
    let rawHandle: OpaquePointer

    init(sampleRate: Double = 48_000) {
        guard let ptr = unring_engine_create(sampleRate) else {
            fatalError("Failed to allocate UnringEngine in Rust core")
        }
        self.rawHandle = ptr
    }

    deinit {
        unring_engine_destroy(rawHandle)
    }

    private var handle: OpaquePointer { rawHandle }

    func setSampleRate(_ sampleRate: Double) {
        unring_engine_set_sample_rate(handle, sampleRate)
    }

    func setEnabled(_ enabled: Bool) {
        unring_engine_set_enabled(handle, enabled)
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        unring_engine_set_spectrum_enabled(handle, enabled)
    }

    func setNotch(
        leftFreqHz: Float,
        leftEnabled: Bool,
        rightFreqHz: Float,
        rightEnabled: Bool,
        width: NotchWidthPreset
    ) {
        unring_engine_set_notch(
            handle,
            leftFreqHz,
            leftEnabled,
            rightFreqHz,
            rightEnabled,
            width.cValue
        )
    }

    func setAmbient(
        rainGain: Float,
        noiseMode: NoiseMode,
        noiseGain: Float,
        notchAmbient: Bool,
        focusAtPitch: Bool
    ) {
        unring_engine_set_ambient(
            handle,
            rainGain,
            noiseMode.cValue,
            noiseGain,
            notchAmbient,
            focusAtPitch
        )
    }

    func setRainBuffer(interleavedStereoI16: [Int16]) {
        if interleavedStereoI16.isEmpty {
            unring_engine_set_rain_buffer_i16(handle, nil, 0)
        } else {
            let frames = interleavedStereoI16.count / 2
            interleavedStereoI16.withUnsafeBufferPointer { ptr in
                unring_engine_set_rain_buffer_i16(handle, ptr.baseAddress, frames)
            }
        }
    }

    var hasRainBuffer: Bool {
        unring_engine_has_rain_buffer(handle)
    }

    func setCalibrationTone(active: Bool, freqHz: Float, gain: Float, ear: EarTarget) {
        unring_engine_set_calibration_tone(handle, active, freqHz, gain, ear.cValue)
    }

    func clearTapBuffer() {
        unring_engine_clear_tap_buffer(handle)
    }

    func pushTapInterleaved(
        input: UnsafePointer<Float>,
        inChannels: UInt32,
        frameCount: UInt32
    ) {
        unring_engine_push_tap_interleaved(handle, input, inChannels, frameCount)
    }

    func pushTapPlanar(
        inLeft: UnsafePointer<Float>,
        inRight: UnsafePointer<Float>?,
        frameCount: UInt32
    ) {
        unring_engine_push_tap_planar(handle, inLeft, inRight, frameCount)
    }

    func renderInterleaved(
        useTapBuffer: Bool,
        output: UnsafeMutablePointer<Float>,
        outChannels: UInt32,
        frameCount: UInt32
    ) {
        unring_engine_render_interleaved(handle, useTapBuffer, output, outChannels, frameCount)
    }

    func renderPlanar(
        useTapBuffer: Bool,
        outLeft: UnsafeMutablePointer<Float>,
        outRight: UnsafeMutablePointer<Float>?,
        frameCount: UInt32
    ) {
        unring_engine_render_planar(handle, useTapBuffer, outLeft, outRight, frameCount)
    }

    func getSpectrum(
        preDB: inout [Float],
        postDB: inout [Float],
        minHz: Float = 60,
        maxHz: Float = 18_000
    ) -> Bool {
        let count = min(preDB.count, postDB.count)
        guard count > 0 else { return false }
        return preDB.withUnsafeMutableBufferPointer { prePtr in
            postDB.withUnsafeMutableBufferPointer { postPtr in
                unring_engine_get_spectrum(
                    handle,
                    prePtr.baseAddress,
                    postPtr.baseAddress,
                    count,
                    minHz,
                    maxHz
                )
            }
        }
    }

    func pollActivity() -> UnringActivitySnapshot {
        unring_engine_poll_activity(handle)
    }
}
