import AVFoundation
import Foundation

enum RainAudioLoaderError: LocalizedError {
    case unreadableFile(String)
    case converterCreationFailed
    case conversionFailed(String)
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): return "Could not read audio file: \(msg)"
        case .converterCreationFailed: return "Could not create audio format converter."
        case .conversionFailed(let msg): return "Audio conversion failed: \(msg)"
        case .emptyAudio: return "Audio file contains no audio frames."
        }
    }
}

/// Decodes any macOS-supported audio file (WAV, FLAC, CAF, AIFF, M4A, MP3) directly into
/// interleaved stereo Int16 PCM at the active audio engine sample rate (50% RAM of Float32).
enum RainAudioLoader {
    static func loadInterleavedStereoI16(
        from url: URL,
        targetSampleRate: Double
    ) throws -> (samples: [Int16], durationSeconds: Double) {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw RainAudioLoaderError.unreadableFile(error.localizedDescription)
        }

        let inputFormat = audioFile.processingFormat
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: true
        ) else {
            throw RainAudioLoaderError.converterCreationFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw RainAudioLoaderError.converterCreationFailed
        }
        if inputFormat.channelCount == 1 {
            converter.channelMap = [0, 0]
        }

        let chunkFrames: AVAudioFrameCount = 8192
        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: chunkFrames
        ) else {
            throw RainAudioLoaderError.converterCreationFailed
        }

        let ratio = targetSampleRate / inputFormat.sampleRate
        let outChunkFrames = AVAudioFrameCount(ceil(Double(chunkFrames) * ratio)) + 1024
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: outChunkFrames
        ) else {
            throw RainAudioLoaderError.converterCreationFailed
        }

        var interleaved: [Int16] = []
        // Add headroom so Swift Array never reallocates & doubles past 22 MB
        let estimatedOutFrames = Int(ceil(Double(audioFile.length) * ratio)) + 8192
        interleaved.reserveCapacity(estimatedOutFrames * 2)

        var reachedEOF = false
        while !reachedEOF {
            var readError: NSError?
            let status = converter.convert(to: outputBuffer, error: &readError) { _, outStatus in
                do {
                    try audioFile.read(into: inputBuffer)
                    if inputBuffer.frameLength == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inputBuffer
                } catch {
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if let readError {
                throw RainAudioLoaderError.conversionFailed(readError.localizedDescription)
            }

            let framesProduced = Int(outputBuffer.frameLength)
            if framesProduced > 0, let ptr = outputBuffer.int16ChannelData?[0] {
                let sampleCount = framesProduced * 2
                let bufferSlice = UnsafeBufferPointer(start: ptr, count: sampleCount)
                interleaved.append(contentsOf: bufferSlice)
            }

            switch status {
            case .endOfStream, .error:
                reachedEOF = true
            case .haveData, .inputRanDry:
                if framesProduced == 0 {
                    reachedEOF = true
                }
            @unknown default:
                reachedEOF = true
            }
        }

        let totalFrames = interleaved.count / 2
        guard totalFrames >= 64 else {
            throw RainAudioLoaderError.emptyAudio
        }
        return (interleaved, Double(totalFrames) / targetSampleRate)
    }

    /// Copies a user-selected rain audio file into ~/Library/Application Support/Unring/ so it persists cleanly.
    static func importRainFile(from sourceURL: URL) throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("Unring", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? "wav" : sourceURL.pathExtension
        let dest = dir.appendingPathComponent("rain_custom.\(ext)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        return dest
    }

    /// Looks for a bundled rain recording (rain.wav / rain.flac / rain.caf / rain.m4a) inside the app bundle.
    static func bundledRainURL() -> URL? {
        for ext in ["wav", "flac", "caf", "aiff", "m4a", "mp3"] {
            if let url = Bundle.main.url(forResource: "rain", withExtension: ext) {
                return url
            }
        }
        return nil
    }
}
