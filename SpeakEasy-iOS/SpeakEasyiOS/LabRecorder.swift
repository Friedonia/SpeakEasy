@preconcurrency import AVFoundation
import Foundation
import UIKit

enum LabRecorderError: LocalizedError {
    case permissionDenied
    case recorderFailed
    case emptyRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Mikrofon-Berechtigung verweigert. Bitte unter Einstellungen → Datenschutz → Mikrofon aktivieren."
        case .recorderFailed:
            return "Audio-Aufnahme konnte nicht gestartet werden."
        case .emptyRecording:
            return "Aufnahme zu kurz oder leer."
        }
    }
}

/// Crash-safe background audio recorder supporting both quick Shazam-style dictation
/// and 4+ hour continuous segmented lab practical recordings.
@MainActor
final class LabAudioRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isPaused = false
    @Published private(set) var activeMode: RecordingMode = .quickDictate
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var chunkCount: Int = 0
    @Published private(set) var bookmarks: [Double] = []

    // Rotate AAC .m4a chunks every 3 minutes so a 4-hour session stays crash-safe (~80 segments)
    static let labChunkDurationSeconds: TimeInterval = 180.0

    private var currentRecorder: AVAudioRecorder?
    private var currentSessionID: UUID?
    private var sessionFolderURL: URL?
    private var recordedChunkPaths: [String] = []
    private var startDate: Date?
    private var accumulatedActiveSeconds: TimeInterval = 0
    private var meterTimer: Timer?
    private var chunkRotateTimer: Timer?
    private var activeChunkIndex = 0
    private var player: AVAudioPlayer?

    func requestMicPermission() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted {
            return true
        }
        return await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start(mode: RecordingMode, sessionsRootURL: URL) async throws {
        guard !isRecording else { return }

        let granted = await requestMicPermission()
        guard granted else {
            throw LabRecorderError.permissionDenied
        }

        let audioSession = AVAudioSession.sharedInstance()
        // Use record-only session (not .playAndRecord) so speaker amp & HFP Bluetooth don't burn battery while recording
        try audioSession.setCategory(.record, mode: .default, options: [])
        try audioSession.setActive(true)

        let sessionID = UUID()
        let folder = sessionsRootURL.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        currentSessionID = sessionID
        sessionFolderURL = folder
        recordedChunkPaths = []
        bookmarks = []
        activeChunkIndex = 0
        chunkCount = 0
        elapsedSeconds = 0
        accumulatedActiveSeconds = 0
        isPaused = false
        activeMode = mode
        startDate = Date()

        try beginNextChunkRecorder()
        isRecording = true

        meterTimer?.invalidate()
        meterTimer = nil
        // Energy optimization: ZERO periodic metering/SwiftUI timer in multi-hour lab mode or while backgrounded!
        if mode == .quickDictate && UIApplication.shared.applicationState == .active {
            startForegroundMeterTimer()
        }

        chunkRotateTimer?.invalidate()
        if mode == .labPractical {
            startChunkRotateTimer()
        }
    }

    private func startChunkRotateTimer() {
        chunkRotateTimer?.invalidate()
        chunkRotateTimer = Timer.scheduledTimer(withTimeInterval: Self.labChunkDurationSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rotateLabChunk()
            }
        }
    }

    func pause() {
        guard isRecording, !isPaused else { return }
        meterTimer?.invalidate()
        meterTimer = nil
        chunkRotateTimer?.invalidate()
        chunkRotateTimer = nil

        if let start = startDate {
            accumulatedActiveSeconds += Date().timeIntervalSince(start)
            startDate = nil
        }
        elapsedSeconds = accumulatedActiveSeconds
        // Pause AVAudioRecorder WITHOUT deactivating AVAudioSession so Lock Screen Live Activity can resume cleanly in background!
        currentRecorder?.pause()
        audioLevel = 0
        isPaused = true
    }

    func resume() throws {
        guard isRecording, isPaused else { return }
        // Attempt direct resume on paused AVAudioRecorder first (works reliably in background without !pri audio session error)
        var resumed = currentRecorder?.record() ?? false
        if !resumed {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .default, options: [])
            try audioSession.setActive(true)
            try beginNextChunkRecorder()
            resumed = true
        }
        guard resumed else {
            throw LabRecorderError.recorderFailed
        }

        startDate = Date()
        isPaused = false

        if activeMode == .quickDictate && UIApplication.shared.applicationState == .active {
            startForegroundMeterTimer()
        } else if activeMode == .labPractical {
            startChunkRotateTimer()
        }
    }

    func setForegroundMeteringActive(_ isActive: Bool) {
        guard isRecording, !isPaused, activeMode == .quickDictate else {
            meterTimer?.invalidate()
            meterTimer = nil
            audioLevel = 0
            return
        }
        if isActive {
            if meterTimer == nil {
                startForegroundMeterTimer()
            }
        } else {
            meterTimer?.invalidate()
            meterTimer = nil
            audioLevel = 0
        }
    }

    private func startForegroundMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isPaused, self.activeMode == .quickDictate else { return }
                self.currentRecorder?.updateMeters()
                let db = self.currentRecorder?.averagePower(forChannel: 0) ?? -60
                let normalized = max(0, min(1, (db + 55.0) / 50.0))
                self.audioLevel = normalized
            }
        }
    }

    var currentActiveDuration: TimeInterval {
        accumulatedActiveSeconds + (startDate.map { Date().timeIntervalSince($0) } ?? 0)
    }

    func addBookmark() {
        guard isRecording else { return }
        bookmarks.append(currentActiveDuration)
    }

    func stop() throws -> (sessionID: UUID, folderURL: URL, chunkRelativePaths: [String], duration: TimeInterval, bookmarks: [Double]) {
        meterTimer?.invalidate()
        meterTimer = nil
        chunkRotateTimer?.invalidate()
        chunkRotateTimer = nil

        currentRecorder?.stop()
        currentRecorder = nil
        isRecording = false
        isPaused = false
        audioLevel = 0

        let activeTail = startDate.map { Date().timeIntervalSince($0) } ?? 0
        let duration = accumulatedActiveSeconds + activeTail
        startDate = nil
        accumulatedActiveSeconds = 0

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        guard let sessionID = currentSessionID,
              let folderURL = sessionFolderURL,
              !recordedChunkPaths.isEmpty else {
            throw LabRecorderError.emptyRecording
        }

        return (sessionID, folderURL, recordedChunkPaths, duration, bookmarks)
    }

    func playSnippet(fileURL: URL, startTime: Double, duration: Double = 3.5) {
        player?.stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: fileURL)
            p.currentTime = max(0, min(startTime, max(0, p.duration - 0.5)))
            p.play()
            player = p
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                if self?.player === p {
                    p.stop()
                }
            }
        } catch {
            NSLog("SpeakEasy iOS snippet playback error: \(error.localizedDescription)")
        }
    }

    func stopSnippet() {
        player?.stop()
        player = nil
    }

    private func rotateLabChunk() {
        guard isRecording else { return }
        let previous = currentRecorder
        do {
            try beginNextChunkRecorder()
            previous?.stop()
        } catch {
            NSLog("SpeakEasy iOS chunk rotation error: \(error.localizedDescription)")
        }
    }

    private func beginNextChunkRecorder() throws {
        guard let folder = sessionFolderURL else {
            throw LabRecorderError.recorderFailed
        }
        activeChunkIndex += 1
        let filename = String(format: "chunk_%04d.m4a", activeChunkIndex)
        let url = folder.appendingPathComponent(filename)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 24_000,
            AVEncoderAudioQualityKey: AVAudioQuality.low.rawValue
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        // Skip metering DSP during long lab/meeting recordings to maximize battery life
        recorder.isMeteringEnabled = (activeMode == .quickDictate)
        guard recorder.record() else {
            throw LabRecorderError.recorderFailed
        }

        currentRecorder = recorder
        recordedChunkPaths.append(filename)
        chunkCount = recordedChunkPaths.count
    }
}

