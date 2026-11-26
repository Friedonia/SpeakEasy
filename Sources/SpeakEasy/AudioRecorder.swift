@preconcurrency import AVFoundation
import Foundation

enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case invalidInputFormat
    case converterCreationFailed
    case emptyRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Mikrofon-Zugriff verweigert. Bitte in den Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon für SpeakEasy erlauben."
        case .invalidInputFormat:
            return "Kein gültiges Mikrofon-Eingabeformat gefunden."
        case .converterCreationFailed:
            return "Audio-Konverter konnte nicht initialisiert werden."
        case .emptyRecording:
            return "Keine Sprache aufgenommen (Aufnahme zu kurz)."
        }
    }
}

private final class PCMBufferAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = Data()

    func append(_ data: Data) {
        lock.lock()
        samples.append(data)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func takeAll() -> Data {
        lock.lock()
        let copy = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
        return copy
    }

    func currentByteCount() -> Int {
        lock.lock()
        let count = samples.count
        lock.unlock()
        return count
    }
}

private final class SingleBufferInputProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var didProvide = false

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if didProvide {
            outStatus.pointee = .noDataNow
            return nil
        }
        didProvide = true
        outStatus.pointee = .haveData
        return buffer
    }
}

private final class AudioLevelTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var smoothedLevel: Float = 0

    func update(from int16Samples: UnsafePointer<Int16>, count: Int) {
        guard count > 0 else { return }
        var sumSquares: Double = 0
        for i in 0..<count {
            let sample = Double(int16Samples[i]) / 32768.0
            sumSquares += sample * sample
        }
        let rms = Float(sqrt(sumSquares / Double(count)))
        let boosted = min(1.0, max(0.0, powf(rms * 11.0, 0.58)))

        lock.lock()
        let coeff: Float = boosted > smoothedLevel ? 0.55 : 0.25
        smoothedLevel = smoothedLevel + coeff * (boosted - smoothedLevel)
        lock.unlock()
    }

    func current() -> Float {
        lock.lock()
        let val = smoothedLevel
        lock.unlock()
        return val
    }

    func reset() {
        lock.lock()
        smoothedLevel = 0
        lock.unlock()
    }
}

private enum AudioTapBridge {
    nonisolated static func installTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        targetSampleRate: Double,
        converter: AVAudioConverter,
        accumulator: PCMBufferAccumulator,
        levelTracker: AudioLevelTracker
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            let ratio = targetSampleRate / inputFormat.sampleRate
            let estimatedFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let convertedBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: max(estimatedFrames, 256)
            ) else {
                return
            }

            var conversionError: NSError?
            let provider = SingleBufferInputProvider(buffer)
            converter.convert(to: convertedBuffer, error: &conversionError) { _, outStatus in
                provider.next(outStatus: outStatus)
            }
            if conversionError == nil,
               convertedBuffer.frameLength > 0,
               let int16Data = convertedBuffer.int16ChannelData {
                let frameCount = Int(convertedBuffer.frameLength)
                levelTracker.update(from: int16Data[0], count: frameCount)
                let byteCount = frameCount * MemoryLayout<Int16>.size
                let chunk = Data(bytes: int16Data[0], count: byteCount)
                accumulator.append(chunk)
            }
        }
    }
}

@MainActor
final class AudioRecorder: ObservableObject {
    nonisolated static let targetSampleRate: Double = 16_000
    nonisolated static let maxChunkSeconds: Double = 25.0

    @Published private(set) var isRecording = false
    @Published private(set) var recordingDuration: TimeInterval = 0
    @Published private(set) var audioLevel: Float = 0

    private var engine: AVAudioEngine?
    private let accumulator = PCMBufferAccumulator()
    private let levelTracker = AudioLevelTracker()
    private var startDate: Date?
    private var durationTimer: Timer?

    func requestPermissionIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func startRecording() async throws {
        guard !isRecording else { return }

        let granted = await requestPermissionIfNeeded()
        guard granted else {
            throw AudioRecorderError.permissionDenied
        }

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.invalidInputFormat
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioRecorderError.converterCreationFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.converterCreationFailed
        }

        accumulator.reset()
        levelTracker.reset()
        audioLevel = 0

        AudioTapBridge.installTap(
            on: inputNode,
            inputFormat: inputFormat,
            targetFormat: targetFormat,
            targetSampleRate: Self.targetSampleRate,
            converter: converter,
            accumulator: accumulator,
            levelTracker: levelTracker
        )

        newEngine.prepare()
        try newEngine.start()

        engine = newEngine
        isRecording = true
        startDate = Date()
        recordingDuration = 0

        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.startDate else { return }
                self.recordingDuration = Date().timeIntervalSince(start)
                self.audioLevel = self.levelTracker.current()
            }
        }
    }

    func stopRecording() throws -> (wavChunks: [Data], duration: TimeInterval) {
        durationTimer?.invalidate()
        durationTimer = nil

        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isRecording = false
        audioLevel = 0
        levelTracker.reset()

        let duration = startDate.map { Date().timeIntervalSince($0) } ?? recordingDuration
        startDate = nil

        let pcmData = Self.trimLeadingAndTrailingSilence(accumulator.takeAll(), sampleRate: Int(Self.targetSampleRate))
        // Require at least ~0.15s of audible speech (16000 * 2 * 0.15 = 4800 bytes)
        guard pcmData.count >= 4800, Self.containsAudibleSpeech(pcmData) else {
            throw AudioRecorderError.emptyRecording
        }

        let chunks = Self.splitPCMIntoWAVChunks(
            pcmData: pcmData,
            sampleRate: Int(Self.targetSampleRate),
            maxChunkSeconds: Self.maxChunkSeconds
        )
        guard !chunks.isEmpty else {
            throw AudioRecorderError.emptyRecording
        }
        return (chunks, max(duration, Double(pcmData.count) / (Self.targetSampleRate * 2.0)))
    }

    /// Reads any recorded audio file (.m4a, .wav, .mp3, .caf) and converts it into 25-second 16kHz mono WAV chunks.
    nonisolated static func loadWAVChunksFromAudioFile(_ fileURL: URL) throws -> (wavChunks: [Data], duration: TimeInterval) {
        let inputFile = try AVAudioFile(forReading: fileURL)
        let inputFormat = inputFile.processingFormat
        let totalFrames = AVAudioFrameCount(inputFile.length)
        guard totalFrames > 0, inputFormat.sampleRate > 0 else {
            throw AudioRecorderError.emptyRecording
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.converterCreationFailed
        }

        var rawPCMData = Data()
        let readChunkFrames: AVAudioFrameCount = 32_768
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: readChunkFrames) else {
            throw AudioRecorderError.converterCreationFailed
        }

        while inputFile.framePosition < inputFile.length {
            let remaining = inputFile.length - inputFile.framePosition
            let framesToRead = AVAudioFrameCount(min(Int64(readChunkFrames), remaining))
            guard framesToRead > 0 else { break }

            inputBuffer.frameLength = 0
            do {
                try inputFile.read(into: inputBuffer, frameCount: framesToRead)
            } catch {
                // CoreAudio can throw nilError right at EOF on AAC/M4A files after all valid frames are read
                if !rawPCMData.isEmpty { break }
                throw error
            }
            if inputBuffer.frameLength == 0 { break }

            let ratio = Self.targetSampleRate / inputFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(outCapacity, 256)) else {
                continue
            }

            var conversionError: NSError?
            let provider = SingleBufferInputProvider(inputBuffer)
            converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
                provider.next(outStatus: outStatus)
            }
            if conversionError == nil,
               outBuffer.frameLength > 0,
               let int16Data = outBuffer.int16ChannelData {
                let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
                rawPCMData.append(Data(bytes: int16Data[0], count: byteCount))
            }
        }

        let duration = Double(rawPCMData.count) / (Self.targetSampleRate * 2.0)
        let trimmedPCM = trimLeadingAndTrailingSilence(rawPCMData, sampleRate: Int(Self.targetSampleRate))
        guard trimmedPCM.count >= 4800, containsAudibleSpeech(trimmedPCM) else {
            throw AudioRecorderError.emptyRecording
        }
        let chunks = splitPCMIntoWAVChunks(pcmData: trimmedPCM, sampleRate: Int(Self.targetSampleRate), maxChunkSeconds: Self.maxChunkSeconds)
        guard !chunks.isEmpty else {
            throw AudioRecorderError.emptyRecording
        }
        return (chunks, duration)
    }

    func cancelRecording() {
        durationTimer?.invalidate()
        durationTimer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isRecording = false
        audioLevel = 0
        levelTracker.reset()
        startDate = nil
        recordingDuration = 0
        accumulator.reset()
    }

    /// Detects whether a 16-bit signed mono PCM buffer contains audible voice/signal beyond mic noise floor.
    nonisolated static func containsAudibleSpeech(_ pcmData: Data, peakThreshold: Int32 = 360, rmsThreshold: Double = 95.0) -> Bool {
        let sampleCount = pcmData.count / 2
        guard sampleCount > 0 else { return false }
        let windowSamples = 320 // 20ms @ 16kHz
        return pcmData.withUnsafeBytes { rawBuf in
            guard let samples = rawBuf.bindMemory(to: Int16.self).baseAddress else { return false }
            var offset = 0
            var activeWindows = 0
            while offset < sampleCount {
                let count = min(windowSamples, sampleCount - offset)
                var maxAbs: Int32 = 0
                var sumSq: Double = 0
                for i in 0..<count {
                    let s = Int32(samples[offset + i])
                    let a = abs(s)
                    if a > maxAbs { maxAbs = a }
                    sumSq += Double(s * s)
                }
                let rms = sqrt(sumSq / Double(count))
                if maxAbs >= peakThreshold || rms >= rmsThreshold {
                    activeWindows += 1
                    if activeWindows >= 3 { return true }
                }
                offset += count
            }
            return false
        }
    }

    /// Trims leading & trailing silence from 16kHz 16-bit mono PCM while preserving 0.24s padding around speech.
    nonisolated static func trimLeadingAndTrailingSilence(_ pcmData: Data, sampleRate: Int = 16_000) -> Data {
        let bytesPerSample = 2
        let totalSamples = pcmData.count / bytesPerSample
        let windowSamples = max(1, sampleRate / 50) // 20ms windows
        let totalWindows = totalSamples / windowSamples
        guard totalWindows > 0 else { return pcmData }

        let padWindows = 12 // 240ms pre/post roll padding so consonants are never clipped
        var firstActive: Int?
        var lastActive: Int?

        pcmData.withUnsafeBytes { rawBuf in
            guard let samples = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
            for w in 0..<totalWindows {
                let start = w * windowSamples
                var maxAbs: Int32 = 0
                var sumSq: Double = 0
                for i in 0..<windowSamples {
                    let s = Int32(samples[start + i])
                    let a = abs(s)
                    if a > maxAbs { maxAbs = a }
                    sumSq += Double(s * s)
                }
                let rms = sqrt(sumSq / Double(windowSamples))
                if maxAbs >= 360 || rms >= 95.0 {
                    if firstActive == nil { firstActive = w }
                    lastActive = w
                }
            }
        }

        guard let first = firstActive, let last = lastActive else {
            return Data()
        }

        let startWindow = max(0, first - padWindows)
        let endWindow = min(totalWindows, last + 1 + padWindows)
        let startByte = startWindow * windowSamples * bytesPerSample
        let endByte = min(pcmData.count, endWindow * windowSamples * bytesPerSample)
        guard endByte > startByte else { return Data() }
        return pcmData.subdata(in: startByte..<endByte)
    }

    nonisolated static func splitPCMIntoWAVChunks(
        pcmData: Data,
        sampleRate: Int = 16_000,
        maxChunkSeconds: Double = 25.0
    ) -> [Data] {
        let trimmed = trimLeadingAndTrailingSilence(pcmData, sampleRate: sampleRate)
        guard trimmed.count >= 3200, containsAudibleSpeech(trimmed) else { return [] }

        let bytesPerSample = 2
        let maxBytesPerChunk = Int(Double(sampleRate) * maxChunkSeconds) * bytesPerSample
        guard maxBytesPerChunk > 0, trimmed.count > maxBytesPerChunk else {
            return [buildWAV(pcmData: trimmed, sampleRate: sampleRate, channels: 1, bitsPerSample: 16)]
        }

        var result: [Data] = []
        var offset = 0
        while offset < trimmed.count {
            let end = min(offset + maxBytesPerChunk, trimmed.count)
            // Keep 2-byte sample alignment
            let alignedEnd = end - ((end - offset) % bytesPerSample)
            if alignedEnd > offset {
                let slice = trimmed.subdata(in: offset..<alignedEnd)
                if containsAudibleSpeech(slice) {
                    let cleanSlice = trimLeadingAndTrailingSilence(slice, sampleRate: sampleRate)
                    if cleanSlice.count >= 3200 {
                        result.append(buildWAV(pcmData: cleanSlice, sampleRate: sampleRate, channels: 1, bitsPerSample: 16))
                    }
                }
            }
            offset = max(alignedEnd, offset + bytesPerSample)
        }
        return result
    }

    nonisolated static func buildWAV(
        pcmData: Data,
        sampleRate: Int = 16_000,
        channels: Int = 1,
        bitsPerSample: Int = 16
    ) -> Data {
        var data = Data()
        let byteRate = UInt32(sampleRate * channels * (bitsPerSample / 8))
        let blockAlign = UInt16(channels * (bitsPerSample / 8))
        let subchunk2Size = UInt32(pcmData.count)
        let chunkSize = 36 + subchunk2Size

        data.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16), to: &data) // PCM fmt chunk size
        appendLE(UInt16(1), to: &data)  // PCM format
        appendLE(UInt16(channels), to: &data)
        appendLE(UInt32(sampleRate), to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(UInt16(bitsPerSample), to: &data)
        data.append(contentsOf: "data".utf8)
        appendLE(subchunk2Size, to: &data)
        data.append(pcmData)
        return data
    }

    nonisolated private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
