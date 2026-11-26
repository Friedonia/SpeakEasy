import AppKit
import Combine
import Foundation

@MainActor
final class AppController: ObservableObject {
    @Published var phase: WidgetPhase = .idle
    @Published var lastTranscript: String = ""
    @Published var lastRecordID: UUID?
    @Published var stagedAttachments: [String] = []
    @Published var stagedAttachmentPaths: [String] = []
    @Published var isDropTargeted: Bool = false
    @Published var availableModels: [String] = []
    @Published var ollamaReachable: Bool = false
    @Published private(set) var audioLevel: Float = 0

    // Visual-only confirmation pulse counters
    @Published private(set) var copyFlashCounter: Int = 0
    @Published private(set) var uploadFlashCounter: Int = 0
    @Published private(set) var floppyFlashCounter: Int = 0
    @Published private(set) var errorFlashCounter: Int = 0
    @Published private(set) var lastErrorMessage: String?

    // Records, Ideas, Semantic Search & Calendar state
    @Published var selectedRecordsTab: RecordsSectionTab = .verlauf
    @Published var isAnalyzingRecords = false
    @Published var isRollingUpDays = false
    @Published var isSearchingIdeas = false
    @Published var isVoiceSearching = false
    @Published var ideaSearchQuery = ""
    @Published var ideaSearchResponse: IdeaSearchResponse?
    @Published var statusBannerMessage: String?

    let settings = AppSettings()
    let recorder = AudioRecorder()
    let recordsStore = RecordsStore()
    let memoryStore = PersonalMemoryStore()
    let transcriber = GemmaTranscriber()
    let intelligence = LocalIntelligenceService()
    let calendarManager = CalendarManager()
    let syncServer = MacSyncServer()

    private enum ActiveClipboardPayload {
        case none
        case transcript(String)
        case merged(text: String, paths: [String])
        case files([URL])
        case image(NSImage)
    }

    private var activePayload: ActiveClipboardPayload = .none
    private var latestPayloadUpdatedAt: Date = .distantPast
    private var latestPayloadSource: String = "mac"
    private var stagedSinceLastTranscription = false
    private var hasActiveTranscriptForMerge = false
    private var copyRequestedWhileTranscribing = false
    private var transcriptionTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var pendingSessionChunks: [String: [Int: URL]] = [:]
    private var downloadsMonitorSource: DispatchSourceFileSystemObject?
    private var downloadsFileDescriptor: Int32 = -1
    private var downloadsCheckWorkItem: DispatchWorkItem?

    init() {
        recorder.$audioLevel.assign(to: &$audioLevel)
        configureSyncServer()
        startDownloadsAirDropMonitor()
        Task {
            await refreshOllamaStatus()
            await rollupPendingPastDays()
            await condenseUnusedSessionsIfNeeded()
        }
    }

    func refreshOllamaStatus() async {
        let reachable = await transcriber.isServerReachable(baseURL: settings.ollamaBaseURL)
        let models = reachable ? await transcriber.fetchAvailableModels(baseURL: settings.ollamaBaseURL) : []
        ollamaReachable = reachable
        if !models.isEmpty {
            availableModels = models
            if !models.contains(settings.selectedModel),
               let gemma = models.first(where: { $0.localizedCaseInsensitiveContains("gemma4") }) {
                settings.selectedModel = gemma
            }
        }
    }

    func toggleRecording() {
        switch phase {
        case .idle, .readyToCopy:
            startRecording()
        case .recording:
            stopRecordingAndTranscribe()
        case .transcribing:
            break
        }
    }

    func startRecording() {
        guard phase != .recording, phase != .transcribing, !isVoiceSearching else { return }
        idleUnloadTask?.cancel()
        Task {
            do {
                try await recorder.startRecording()
                lastErrorMessage = nil
                phase = .recording
                hasActiveTranscriptForMerge = false
                copyRequestedWhileTranscribing = false
                // Keep freshly staged photo if the user dragged it right before hitting Mic
                if !stagedSinceLastTranscription {
                    stagedAttachments = []
                    stagedAttachmentPaths = []
                }
            } catch {
                phase = .idle
                reportError(error.localizedDescription)
            }
        }
    }

    func stopRecordingAndTranscribe() {
        guard phase == .recording else { return }
        do {
            let (chunks, duration) = try recorder.stopRecording()
            phase = .transcribing

            let model = settings.selectedModel
            let baseURL = settings.ollamaBaseURL
            let autoStart = settings.autoStartOllama

            let hints = memoryStore.transcriptionHints()
            transcriptionTask?.cancel()
            transcriptionTask = Task {
                do {
                    let transcript = try await transcriber.transcribe(
                        wavChunks: chunks,
                        model: model,
                        baseURL: baseURL,
                        autoStartOllama: autoStart,
                        vocabularyTerms: hints.terms,
                        aliasMap: hints.aliases
                    )
                    guard !Task.isCancelled else { return }

                    self.lastTranscript = transcript
                    self.stagedSinceLastTranscription = false
                    self.hasActiveTranscriptForMerge = true
                    self.latestPayloadUpdatedAt = Date()
                    self.latestPayloadSource = "mac"

                    if self.stagedAttachmentPaths.isEmpty {
                        self.activePayload = .transcript(transcript)
                    } else {
                        self.activePayload = .merged(text: transcript, paths: self.stagedAttachmentPaths)
                    }

                    let record = self.recordsStore.addAutoTranscript(
                        text: transcript,
                        model: model,
                        durationSeconds: duration,
                        attachments: self.stagedAttachments,
                        attachmentPaths: self.stagedAttachmentPaths
                    )
                    self.lastRecordID = record.id
                    self.ollamaReachable = true
                    self.phase = .readyToCopy

                    if self.settings.autoCopyOnFinish || self.copyRequestedWhileTranscribing {
                        self.copyRequestedWhileTranscribing = false
                        if self.stagedAttachmentPaths.isEmpty {
                            ClipboardManager.copyText(transcript)
                        } else {
                            ClipboardManager.copyMerged(text: transcript, attachmentPaths: self.stagedAttachmentPaths)
                        }
                        self.copyFlashCounter += 1
                    }

                    // Background local categorization, summary & calendar date extraction
                    Task {
                        await self.analyzeRecord(id: record.id)
                        self.scheduleIdleModelUnload()
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.phase = .idle
                    self.reportError(error.localizedDescription)
                }
            }
        } catch {
            phase = .idle
            reportError(error.localizedDescription)
        }
    }

    func copyCurrentPayload() {
        if phase == .transcribing {
            copyRequestedWhileTranscribing = true
            return
        }
        let flags = NSEvent.modifierFlags
        if flags.contains(.option), copyStagedAttachmentAgain() {
            return
        }
        if flags.contains(.shift), !lastTranscript.isEmpty {
            ClipboardManager.copyText(lastTranscript)
            copyFlashCounter += 1
            if phase == .readyToCopy {
                phase = .idle
            }
            return
        }

        switch activePayload {
        case .merged(let text, let paths):
            ClipboardManager.copyMerged(text: text, attachmentPaths: paths)
            copyFlashCounter += 1
            stagedSinceLastTranscription = false
            if phase == .readyToCopy {
                phase = .idle
            }
        case .transcript(let text):
            if !stagedAttachmentPaths.isEmpty && stagedSinceLastTranscription {
                ClipboardManager.copyMerged(text: text, attachmentPaths: stagedAttachmentPaths)
            } else {
                ClipboardManager.copyText(text)
            }
            copyFlashCounter += 1
            stagedSinceLastTranscription = false
            if phase == .readyToCopy {
                phase = .idle
            }
        case .files(let urls):
            let names = ClipboardManager.copyFiles(urls)
            if !names.isEmpty {
                copyFlashCounter += 1
            }
            stagedSinceLastTranscription = false
            if phase == .readyToCopy {
                phase = .idle
            }
        case .image(let img):
            ClipboardManager.copyImage(img)
            copyFlashCounter += 1
            stagedSinceLastTranscription = false
            if phase == .readyToCopy {
                phase = .idle
            }
        case .none:
            // Fallback to newest transcript if available
            if !lastTranscript.isEmpty {
                ClipboardManager.copyText(lastTranscript)
                copyFlashCounter += 1
            } else {
                errorFlashCounter += 1
            }
        }
    }

    // MARK: - iPhone Wi-Fi Bonjour Auto-Sync & Shared Latest Clipboard

    private func configureSyncServer() {
        syncServer.onGetLatestClipboard = { [weak self] in
            await MainActor.run {
                guard let self else {
                    return SharedClipboardSnapshot(text: "", timestampEpoch: 0, source: "mac")
                }
                let sysText = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let bestText = !self.lastTranscript.isEmpty ? self.lastTranscript : sysText
                return SharedClipboardSnapshot(
                    text: bestText,
                    timestampEpoch: self.latestPayloadUpdatedAt.timeIntervalSince1970,
                    source: self.latestPayloadSource
                )
            }
        }

        syncServer.onReceiveClip = { [weak self] data in
            guard let self else { return (false, "", "Sonstiges") }
            return await self.handleIncomingPhoneClip(data)
        }

        syncServer.onReceiveSessionChunk = { [weak self] data in
            guard let self else { return (false, 0) }
            return await self.handleIncomingPhoneSessionChunk(data)
        }

        syncServer.onReceiveSession = { [weak self] data in
            guard let self else { return (false, "", "Labor", "", "") }
            return await self.handleIncomingPhoneSession(data)
        }

        syncServer.start()
    }

    private func handleIncomingPhoneClip(_ data: Data) async -> (ok: Bool, text: String, category: String) {
        struct ClipPayload: Decodable {
            let id: String?
            let text: String?
            let audioBase64: String?
            let audioExt: String?
            let duration: Double?
        }
        guard let req = try? JSONDecoder().decode(ClipPayload.self, from: data) else {
            return (false, "", "Sonstiges")
        }

        idleUnloadTask?.cancel()
        var finalText = (req.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = req.duration ?? 0

        // Prefer transcribing the iPhone audio with local Mac Gemma 4 + personal Jargon dictionary when reachable
        if let b64 = req.audioBase64, !b64.isEmpty,
           let audioData = Data(base64Encoded: b64),
           await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama) {
            let ext = (req.audioExt?.isEmpty == false) ? req.audioExt! : "m4a"
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("iphone_sync_\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            if (try? audioData.write(to: tmpURL)) != nil,
               let loaded = try? AudioRecorder.loadWAVChunksFromAudioFile(tmpURL) {
                let hints = memoryStore.transcriptionHints()
                if let gemmaText = try? await transcriber.transcribe(
                    wavChunks: loaded.wavChunks,
                    model: settings.selectedModel,
                    baseURL: settings.ollamaBaseURL,
                    autoStartOllama: settings.autoStartOllama,
                    vocabularyTerms: hints.terms,
                    aliasMap: hints.aliases
                ), !gemmaText.isEmpty {
                    finalText = gemmaText
                }
            }
        }

        guard !finalText.isEmpty else {
            return (false, "", "Sonstiges")
        }

        // Newest iPhone dictation cleanly becomes the strictly latest clipboard payload on Mac
        stagedAttachments = []
        stagedAttachmentPaths = []
        stagedSinceLastTranscription = false
        hasActiveTranscriptForMerge = true
        lastTranscript = finalText
        activePayload = .transcript(finalText)
        latestPayloadUpdatedAt = Date()
        latestPayloadSource = "iphone"
        phase = .readyToCopy

        ClipboardManager.copyText(finalText)
        copyFlashCounter += 1
        uploadFlashCounter += 1

        let record = recordsStore.addAutoTranscript(
            text: finalText,
            model: "iPhone → \(settings.selectedModel)",
            durationSeconds: duration,
            attachments: ["iPhone Mikrofon"]
        )
        lastRecordID = record.id
        setBanner("iPhone-Diktat empfangen & ins Mac-Clipboard kopiert ✓")

        await analyzeRecord(id: record.id)
        scheduleIdleModelUnload()
        let updatedCat = recordsStore.records.first(where: { $0.id == record.id })?.category ?? "Sonstiges"
        return (true, finalText, updatedCat)
    }

    private func handleIncomingPhoneSessionChunk(_ data: Data) async -> (ok: Bool, received: Int) {
        struct ChunkPayload: Decodable {
            let sessionId: String
            let chunkIndex: Int
            let audioBase64: String
            let ext: String?
        }
        guard let req = try? JSONDecoder().decode(ChunkPayload.self, from: data),
              !req.sessionId.isEmpty,
              let audioData = Data(base64Encoded: req.audioBase64),
              !audioData.isEmpty else {
            return (false, 0)
        }

        let ext = (req.ext?.isEmpty == false) ? req.ext! : "m4a"
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakeasy_session_\(req.sessionId)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent(String(format: "chunk_%04d.\(ext)", req.chunkIndex))
        do {
            try audioData.write(to: fileURL, options: .atomic)
            var map = pendingSessionChunks[req.sessionId] ?? [:]
            map[req.chunkIndex] = fileURL
            pendingSessionChunks[req.sessionId] = map
            return (true, map.count)
        } catch {
            return (false, 0)
        }
    }

    private func handleIncomingPhoneSession(_ data: Data) async -> (ok: Bool, title: String, category: String, reportMarkdown: String, fullTranscript: String) {
        struct SessionPayload: Decodable {
            let id: String?
            let title: String?
            let kind: String?
            let institute: String?
            let duration: Double?
            let reportMarkdown: String?
            let fullTranscript: String?
            let audioChunksBase64: [String]?
        }
        guard let req = try? JSONDecoder().decode(SessionPayload.self, from: data) else {
            return (false, "", "Labor", "", "")
        }

        idleUnloadTask?.cancel()
        let sessionIDKey = req.id ?? ""
        var tempCleanupDirs: [URL] = []
        defer {
            for dir in tempCleanupDirs {
                try? FileManager.default.removeItem(at: dir)
            }
            if !sessionIDKey.isEmpty {
                pendingSessionChunks.removeValue(forKey: sessionIDKey)
            }
        }

        var audioChunkURLs: [URL] = []
        if !sessionIDKey.isEmpty, let staged = pendingSessionChunks[sessionIDKey] {
            let sortedPairs = staged.sorted { $0.key < $1.key }
            audioChunkURLs = sortedPairs.map(\.value)
            if let firstDir = audioChunkURLs.first?.deletingLastPathComponent() {
                tempCleanupDirs.append(firstDir)
            }
        } else if let inlineChunks = req.audioChunksBase64, !inlineChunks.isEmpty {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("speakeasy_inline_\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            tempCleanupDirs.append(folder)
            for (idx, b64) in inlineChunks.enumerated() {
                if let d = Data(base64Encoded: b64) {
                    let u = folder.appendingPathComponent(String(format: "chunk_%04d.m4a", idx))
                    if (try? d.write(to: u)) != nil {
                        audioChunkURLs.append(u)
                    }
                }
            }
        }

        var transcript = (req.fullTranscript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var measuredDuration = req.duration ?? 0
        let hints = memoryStore.transcriptionHints()

        // Mac-First heavy lifting: transcribe uploaded .m4a chunks cleanly via Gemma 4 on Mac!
        if !audioChunkURLs.isEmpty {
            phase = .transcribing
            isAnalyzingRecords = true
            setBanner("iPhone-Aufnahme wird auf dem Mac mit Gemma 4 ausgewertet…")

            let ollamaReady = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
            var transcribedParts: [String] = []
            var offsetSeconds: Double = 0
            var totalAudioDuration: Double = 0

            for chunkURL in audioChunkURLs {
                if ollamaReady, let loaded = try? AudioRecorder.loadWAVChunksFromAudioFile(chunkURL) {
                    totalAudioDuration += loaded.duration
                    if let chunkText = try? await transcriber.transcribe(
                        wavChunks: loaded.wavChunks,
                        model: settings.selectedModel,
                        baseURL: settings.ollamaBaseURL,
                        autoStartOllama: settings.autoStartOllama,
                        vocabularyTerms: hints.terms,
                        aliasMap: hints.aliases
                    ), !chunkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let m = Int(offsetSeconds) / 60
                        let s = Int(offsetSeconds) % 60
                        transcribedParts.append(String(format: "[%02d:%02d] %@", m, s, chunkText))
                    }
                    offsetSeconds += loaded.duration
                }
            }

            if totalAudioDuration > measuredDuration {
                measuredDuration = totalAudioDuration
            }
            let gemmaCombined = transcribedParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !gemmaCombined.isEmpty {
                transcript = gemmaCombined
            }
        }

        defer {
            phase = .idle
            isAnalyzingRecords = false
        }

        let fallbackReport = (req.reportMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = transcript.isEmpty ? fallbackReport : transcript
        guard !combined.isEmpty else {
            return (false, "", "Labor", "", "")
        }

        let titleBase = (req.title?.isEmpty == false) ? req.title! : "iPhone Sitzung"
        let duration = measuredDuration
        let record = recordsStore.addAutoTranscript(
            text: combined,
            model: audioChunkURLs.isEmpty ? "iPhone Sync" : "iPhone Audio → \(settings.selectedModel)",
            durationSeconds: duration,
            attachments: ["iPhone (\(req.kind ?? "Labor"))"]
        )
        _ = recordsStore.markSavedExplicitly(id: record.id)
        lastRecordID = record.id

        let requestedKind: StudySessionKind = (req.kind?.lowercased().contains("vorlesung") == true) ? .vorlesung
            : ((req.kind?.lowercased().contains("meeting") == true) ? .meeting : .labor)
        var finalCat = requestedKind.rawValue
        var finalTitle = titleBase
        var finalReport = fallbackReport.isEmpty ? combined : fallbackReport
        var clipboardText = finalReport

        if await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama),
           let analysis = try? await intelligence.analyzeRecord(
               text: combined,
               existingCategories: recordsStore.allCategories,
               existingPeopleSummary: memoryStore.existingPeoplePromptSummaries(),
               existingVocabularyTerms: memoryStore.vocabulary.map(\.term),
               referenceDate: Date(),
               model: settings.selectedModel,
               baseURL: settings.ollamaBaseURL
           ) {
            recordsStore.applyAnalysis(analysis, to: record.id)
            memoryStore.ingestAnalysis(analysis, rawText: combined, durationSeconds: duration, recordID: record.id, timestamp: record.createdAt)
            let resolvedKind = analysis.sessionKind ?? requestedKind
            finalCat = resolvedKind.rawValue
            if !analysis.title.isEmpty {
                finalTitle = analysis.title
            }
            finalReport = analysis.summary
            clipboardText = analysis.summary

            // Guarantee session lands in Meetings & Vorlesungen & Labor even if LLM omitted sessionKind
            if analysis.sessionKind == nil {
                memoryStore.addOrUpdateSession(StudyOrMeetingSession(
                    title: finalTitle,
                    kind: resolvedKind,
                    durationSeconds: duration,
                    summary: analysis.summary,
                    keyPoints: analysis.sessionKeyPoints,
                    actionItems: analysis.sessionActionItems,
                    rawTranscript: combined,
                    sourceRecordID: record.id
                ))
            }

            if resolvedKind == .labor || finalCat.localizedCaseInsensitiveContains("labor") {
                if let labMD = try? await intelligence.generateLabReport(title: finalTitle, transcript: combined, model: settings.selectedModel, baseURL: settings.ollamaBaseURL) {
                    _ = recordsStore.saveLabReportMarkdown(title: finalTitle, reportMarkdown: labMD, fullTranscript: combined)
                    finalReport = labMD
                    clipboardText = labMD
                }
            }
            scheduleIdleModelUnload()
        } else {
            memoryStore.addOrUpdateSession(StudyOrMeetingSession(
                title: titleBase,
                kind: requestedKind,
                durationSeconds: duration,
                summary: fallbackReport.isEmpty ? titleBase : fallbackReport,
                rawTranscript: combined,
                sourceRecordID: record.id
            ))
            if requestedKind == .labor {
                _ = recordsStore.saveLabReportMarkdown(title: titleBase, reportMarkdown: finalReport, fullTranscript: combined)
            }
        }

        stagedAttachments = []
        stagedAttachmentPaths = []
        stagedSinceLastTranscription = false
        lastTranscript = clipboardText
        activePayload = .transcript(clipboardText)
        latestPayloadUpdatedAt = Date()
        latestPayloadSource = "iphone"
        phase = .readyToCopy
        ClipboardManager.copyText(clipboardText)
        copyFlashCounter += 1
        uploadFlashCounter += 1
        setBanner("iPhone-\(finalCat) automatisch empfangen & ausgewertet ✓")
        return (true, finalTitle, finalCat, finalReport, combined)
    }

    private func startDownloadsAirDropMonitor() {
        let downloadsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let fd = open(downloadsURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        downloadsFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: DispatchQueue.main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleDownloadsAutoImportCheck()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        downloadsMonitorSource = source
    }

    private func scheduleDownloadsAutoImportCheck() {
        downloadsCheckWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                await self?.importFreshAirDroppedSpeakEasyBundles()
            }
        }
        downloadsCheckWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    private func importFreshAirDroppedSpeakEasyBundles() async {
        let fm = FileManager.default
        let downloadsURL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: downloadsURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let importedKey = "speakeasy.importedDownloadsSignatures"
        var imported = Set(UserDefaults.standard.stringArray(forKey: importedKey) ?? [])
        let now = Date()

        // Find freshly AirDropped SpeakEasy session reports (within last 60s)
        let mdCandidates = entries.filter { url in
            let name = url.lastPathComponent
            let isSpeakEasyDoc = url.pathExtension.lowercased() == "md" &&
                (name.hasPrefix("Labor_") || name.hasPrefix("Vorlesung_") || name.hasPrefix("Meeting_"))
            guard isSpeakEasyDoc else { return false }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true, let mod = vals?.contentModificationDate else { return false }
            guard abs(now.timeIntervalSince(mod)) < 60 else { return false }
            let sig = "\(name)|\(Int(mod.timeIntervalSince1970))"
            guard !imported.contains(sig),
                  let head = try? String(contentsOf: url, encoding: .utf8),
                  head.contains("## Vollständiges Wortprotokoll") else {
                return false
            }
            return true
        }

        guard let docURL = mdCandidates.first else { return }
        let modDate = (try? docURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
        imported.insert("\(docURL.lastPathComponent)|\(Int(modDate.timeIntervalSince1970))")

        // Gather matching AirDropped chunk_*.m4a / Volltext.txt modified within +-90s of the .md file
        var bundleURLs: [URL] = [docURL]
        for url in entries where url != docURL {
            let name = url.lastPathComponent.lowercased()
            let isSibling = (name.hasPrefix("chunk_") && url.pathExtension.lowercased() == "m4a") || name == "volltext.txt"
            guard isSibling,
                  let mod = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  abs(mod.timeIntervalSince(modDate)) < 90 else {
                continue
            }
            bundleURLs.append(url)
            imported.insert("\(url.lastPathComponent)|\(Int(mod.timeIntervalSince1970))")
        }

        UserDefaults.standard.set(Array(imported.suffix(100)), forKey: importedKey)
        await importDroppedSessionFiles(bundleURLs)
    }

    @discardableResult
    func copyStagedAttachmentAgain() -> Bool {
        guard let firstPath = stagedAttachmentPaths.first,
              FileManager.default.fileExists(atPath: firstPath) else {
            return false
        }
        let url = URL(fileURLWithPath: firstPath)
        if ClipboardManager.isImageFile(url) {
            if ClipboardManager.copyImageFile(url) {
                uploadFlashCounter += 1
                copyFlashCounter += 1
                return true
            }
        } else {
            let names = ClipboardManager.copyFiles([url])
            if !names.isEmpty {
                uploadFlashCounter += 1
                copyFlashCounter += 1
                return true
            }
        }
        return false
    }

    func saveWithFloppy() {
        guard let recordID = lastRecordID else {
            errorFlashCounter += 1
            return
        }
        let ok = recordsStore.markSavedExplicitly(
            id: recordID,
            attachments: stagedAttachments,
            attachmentPaths: stagedAttachmentPaths
        )
        if ok {
            floppyFlashCounter += 1
            if let rec = recordsStore.records.first(where: { $0.id == recordID }), !rec.isAnalyzed {
                Task {
                    await analyzeRecord(id: recordID)
                }
            }
        } else {
            errorFlashCounter += 1
        }
    }

    func openPlusFilePicker() {
        ClipboardManager.presentFilePicker(initialDirectory: settings.photoWatchPath) { [weak self] urls in
            Task { @MainActor [weak self] in
                self?.handleDroppedFiles(urls)
            }
        }
    }

    func copyLatestImageFromWatchPath() {
        guard let latest = ClipboardManager.latestImageURL(inDirectory: settings.photoWatchPath) else {
            errorFlashCounter += 1
            return
        }
        stageDroppedOrPickedFiles([latest])
    }

    /// Smart drop router: AirDropped Lab Reports, Lectures, Meetings, Audio (.m4a/.wav) or .md/.txt
    /// are automatically transcribed & categorized; dropped images/screenshots go to the merged Clipboard flow.
    func handleDroppedFiles(_ rawURLs: [URL]) {
        var expanded: [URL] = []
        let fm = FileManager.default
        for url in rawURLs {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    expanded.append(contentsOf: children)
                }
            } else {
                expanded.append(url)
            }
        }

        let audioExts: Set<String> = ["m4a", "wav", "mp3", "caf", "aac"]
        let docExts: Set<String> = ["md", "txt", "json"]

        let hasAudioOrReport = expanded.contains {
            let ext = $0.pathExtension.lowercased()
            return audioExts.contains(ext) || docExts.contains(ext)
        }

        if hasAudioOrReport {
            Task {
                await self.importDroppedSessionFiles(expanded)
            }
        } else {
            stageDroppedOrPickedFiles(expanded.isEmpty ? rawURLs : expanded)
        }
    }

    func importDroppedSessionFiles(_ urls: [URL]) async {
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            reportError("Ollama ist nicht erreichbar. Bitte starte Ollama zum Auswerten.")
            return
        }

        phase = .transcribing
        isAnalyzingRecords = true
        defer {
            isAnalyzingRecords = false
            scheduleIdleModelUnload()
        }

        do {
            let audioExts: Set<String> = ["m4a", "wav", "mp3", "caf", "aac"]
            let textURLs = urls.filter { ["txt", "md"].contains($0.pathExtension.lowercased()) }
            let audioURLs = urls.filter { audioExts.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            // Prefer full text / markdown already transcribed on iPhone if present alongside audio
            let sortedTexts = textURLs.sorted { a, b in
                let aFull = a.lastPathComponent.localizedCaseInsensitiveContains("volltext")
                let bFull = b.lastPathComponent.localizedCaseInsensitiveContains("volltext")
                if aFull != bFull { return aFull && !bFull }
                return a.lastPathComponent < b.lastPathComponent
            }

            var combinedText = ""
            var totalDuration: Double = 0
            let titleBase = (sortedTexts.first ?? audioURLs.first ?? urls.first)?
                .deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "Laborbericht_", with: "") ?? "Importierte Aufnahme"

            if !audioURLs.isEmpty {
                let hints = memoryStore.transcriptionHints()
                var transcriptParts: [String] = []
                var offsetSeconds: Double = 0
                for audioURL in audioURLs {
                    let loaded = try AudioRecorder.loadWAVChunksFromAudioFile(audioURL)
                    totalDuration += loaded.duration
                    let chunkText = try await transcriber.transcribe(
                        wavChunks: loaded.wavChunks,
                        model: settings.selectedModel,
                        baseURL: settings.ollamaBaseURL,
                        autoStartOllama: settings.autoStartOllama,
                        vocabularyTerms: hints.terms,
                        aliasMap: hints.aliases
                    )
                    if !chunkText.isEmpty {
                        let m = Int(offsetSeconds) / 60
                        let s = Int(offsetSeconds) % 60
                        transcriptParts.append(String(format: "[%02d:%02d] %@", m, s, chunkText))
                    }
                    offsetSeconds += loaded.duration
                }
                combinedText = transcriptParts.joined(separator: "\n")
            } else if !sortedTexts.isEmpty {
                let parts = try sortedTexts.map { try String(contentsOf: $0, encoding: .utf8) }
                combinedText = parts.joined(separator: "\n\n")
            }

            combinedText = combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !combinedText.isEmpty else {
                phase = .idle
                errorFlashCounter += 1
                return
            }

            let record = recordsStore.addAutoTranscript(
                text: combinedText,
                model: settings.selectedModel,
                durationSeconds: totalDuration,
                attachments: urls.map(\.lastPathComponent),
                attachmentPaths: urls.map(\.path)
            )
            _ = recordsStore.markSavedExplicitly(id: record.id)
            lastRecordID = record.id

            let analysis = try await intelligence.analyzeRecord(
                text: combinedText,
                existingCategories: recordsStore.allCategories,
                existingPeopleSummary: memoryStore.existingPeoplePromptSummaries(),
                existingVocabularyTerms: memoryStore.vocabulary.map(\.term),
                referenceDate: Date(),
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            recordsStore.applyAnalysis(analysis, to: record.id)
            memoryStore.ingestAnalysis(
                analysis,
                rawText: combinedText,
                durationSeconds: totalDuration,
                recordID: record.id,
                timestamp: record.createdAt
            )

            // If recognized as a Lab Report (or filename hints Lab), generate full Lab Protocol Markdown
            var clipboardOutput = analysis.summary
            let looksLikeLab = analysis.sessionKind == .labor
                || analysis.category.localizedCaseInsensitiveContains("labor")
                || titleBase.localizedCaseInsensitiveContains("labor")
            if looksLikeLab {
                let labMarkdown = try await intelligence.generateLabReport(
                    title: analysis.title.isEmpty ? titleBase : analysis.title,
                    transcript: combinedText,
                    model: settings.selectedModel,
                    baseURL: settings.ollamaBaseURL
                )
                _ = recordsStore.saveLabReportMarkdown(
                    title: analysis.title.isEmpty ? titleBase : analysis.title,
                    reportMarkdown: labMarkdown,
                    fullTranscript: combinedText
                )
                clipboardOutput = labMarkdown
                // Also ensure it is stored under Sitzungen (Labor) even if not tagged by analyzer
                if analysis.sessionKind == nil {
                    memoryStore.addOrUpdateSession(StudyOrMeetingSession(
                        title: analysis.title,
                        kind: .labor,
                        durationSeconds: totalDuration,
                        summary: analysis.summary,
                        keyPoints: analysis.sessionKeyPoints,
                        actionItems: analysis.sessionActionItems,
                        rawTranscript: combinedText,
                        sourceRecordID: record.id
                    ))
                }
            }

            lastTranscript = clipboardOutput
            hasActiveTranscriptForMerge = true
            activePayload = .transcript(clipboardOutput)
            phase = .readyToCopy
            uploadFlashCounter += 1
            if settings.autoCopyOnFinish {
                ClipboardManager.copyText(clipboardOutput)
                copyFlashCounter += 1
            }
            setBanner("Importiert & kategorisiert als [\(analysis.sessionKind?.rawValue ?? analysis.category)] ✓")
        } catch {
            phase = .idle
            errorFlashCounter += 1
            reportError("Import fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func stageDroppedOrPickedFiles(_ urls: [URL]) {
        let names = ClipboardManager.copyFiles(urls)
        guard !names.isEmpty else {
            errorFlashCounter += 1
            return
        }
        stagedAttachments = names
        var persistedPaths: [String] = []
        for url in urls {
            if ClipboardManager.isImageFile(url), let img = NSImage(contentsOf: url),
               let saved = recordsStore.saveImageAttachment(img, preferredName: url.lastPathComponent) {
                persistedPaths.append(saved)
            } else if FileManager.default.fileExists(atPath: url.path) {
                persistedPaths.append(url.path)
            }
        }
        stagedAttachmentPaths = persistedPaths
        stagedSinceLastTranscription = true

        if hasActiveTranscriptForMerge, !lastTranscript.isEmpty {
            activePayload = .merged(text: lastTranscript, paths: persistedPaths)
            if let recordID = lastRecordID {
                recordsStore.attachFiles(to: recordID, attachments: names, attachmentPaths: persistedPaths)
            }
        } else {
            activePayload = .files(urls)
        }
        uploadFlashCounter += 1
        if phase == .idle {
            phase = .readyToCopy
        }
    }

    func stageDroppedImage(_ image: NSImage, displayName: String = "Bild") {
        ClipboardManager.copyImage(image)
        stagedAttachments = [displayName]
        if let savedPath = recordsStore.saveImageAttachment(image, preferredName: displayName) {
            stagedAttachmentPaths = [savedPath]
        } else {
            stagedAttachmentPaths = []
        }
        stagedSinceLastTranscription = true

        if hasActiveTranscriptForMerge, !lastTranscript.isEmpty, !stagedAttachmentPaths.isEmpty {
            activePayload = .merged(text: lastTranscript, paths: stagedAttachmentPaths)
            if let recordID = lastRecordID {
                recordsStore.attachFiles(to: recordID, attachments: stagedAttachments, attachmentPaths: stagedAttachmentPaths)
            }
        } else {
            activePayload = .image(image)
        }
        uploadFlashCounter += 1
        if phase == .idle {
            phase = .readyToCopy
        }
    }

    func stageDroppedText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ClipboardManager.copyText(trimmed)
        lastTranscript = trimmed
        activePayload = .transcript(trimmed)
        uploadFlashCounter += 1
        if phase == .idle {
            phase = .readyToCopy
        }
    }

    // MARK: - Local Gemma Categorization, Daily Rollup, Idea Search & Calendar

    func analyzeRecord(id: UUID) async {
        guard let record = recordsStore.records.first(where: { $0.id == id }) else { return }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else { return }

        isAnalyzingRecords = true
        defer { isAnalyzingRecords = false }

        do {
            let analysis = try await intelligence.analyzeRecord(
                text: record.text,
                existingCategories: recordsStore.allCategories,
                existingPeopleSummary: memoryStore.existingPeoplePromptSummaries(),
                existingVocabularyTerms: memoryStore.vocabulary.map(\.term),
                referenceDate: record.createdAt,
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            recordsStore.applyAnalysis(analysis, to: id)
            memoryStore.ingestAnalysis(
                analysis,
                rawText: record.text,
                durationSeconds: record.durationSeconds,
                recordID: id,
                timestamp: record.createdAt
            )
        } catch {
            NSLog("SpeakEasy analyzeRecord error: \(error.localizedDescription)")
        }
    }

    func analyzeAllPendingRecords() async {
        let pending = recordsStore.records.filter { !$0.isAnalyzed }
        guard !pending.isEmpty else {
            setBanner("Alle Aufzeichnungen sind bereits kategorisiert.")
            return
        }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            setBanner("Ollama ist nicht erreichbar.")
            return
        }

        isAnalyzingRecords = true
        defer { isAnalyzingRecords = false }

        for rec in pending {
            do {
                let analysis = try await intelligence.analyzeRecord(
                    text: rec.text,
                    existingCategories: recordsStore.allCategories,
                    existingPeopleSummary: memoryStore.existingPeoplePromptSummaries(),
                    existingVocabularyTerms: memoryStore.vocabulary.map(\.term),
                    referenceDate: rec.createdAt,
                    model: settings.selectedModel,
                    baseURL: settings.ollamaBaseURL
                )
                recordsStore.applyAnalysis(analysis, to: rec.id)
                memoryStore.ingestAnalysis(
                    analysis,
                    rawText: rec.text,
                    durationSeconds: rec.durationSeconds,
                    recordID: rec.id,
                    timestamp: rec.createdAt
                )
            } catch {
                NSLog("SpeakEasy backfill error: \(error.localizedDescription)")
            }
        }
        setBanner("\(pending.count) Einträge lokal kategorisiert.")
    }

    func rollupPendingPastDays() async {
        let pendingDays = recordsStore.pendingPastDayKeys()
        guard !pendingDays.isEmpty else { return }
        for dayKey in pendingDays {
            await rollupDay(dateKey: dayKey)
        }
    }

    func condenseUnusedSessionsIfNeeded() async {
        let due = memoryStore.sessionsEligibleForMonthlyCondensation()
        guard !due.isEmpty else { return }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else { return }

        for session in due {
            await condenseSessionNow(id: session.id)
        }
    }

    func condenseSessionNow(id: UUID) async {
        guard let session = memoryStore.sessions.first(where: { $0.id == id }) else { return }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            setBanner("Ollama ist nicht erreichbar.")
            return
        }
        isRollingUpDays = true
        defer {
            isRollingUpDays = false
            scheduleIdleModelUnload()
        }
        do {
            let condensed = try await intelligence.condenseSessionForArchive(
                session: session,
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            memoryStore.applyMonthlyCondensation(
                sessionID: id,
                condensedSummary: condensed.summary,
                keyPoints: condensed.keyPoints,
                actionItems: condensed.actionItems
            )
            setBanner("Sitzung „\(session.title)“ zusammengefasst & archiviert ✓")
        } catch {
            setBanner("Zusammenfassung fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func updateRecordTextAndLearn(recordID: UUID, correctedText: String) {
        guard let oldText = recordsStore.updateRecordText(id: recordID, newText: correctedText) else { return }
        memoryStore.learnCorrection(originalText: oldText, correctedText: correctedText)
        setBanner("Text aktualisiert & Korrektur ins Wörterbuch gelernt ✓")
    }

    func saveTextMessageForPerson(personID: UUID, text: String, alsoAnalyzeWithGemma: Bool = true) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        memoryStore.addDirectNoteToPerson(personID: personID, text: trimmed, sourceLabel: "Text / Nachricht")
        setBanner("Text in Personen-Kartei gespeichert ✓")

        guard alsoAnalyzeWithGemma,
              let card = memoryStore.people.first(where: { $0.id == personID }) else { return }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else { return }
        do {
            let contextualText = "Nachricht / Notiz zu \(card.displayTitle): \(trimmed)"
            let analysis = try await intelligence.analyzeRecord(
                text: contextualText,
                existingCategories: recordsStore.allCategories,
                existingPeopleSummary: memoryStore.existingPeoplePromptSummaries(),
                existingVocabularyTerms: memoryStore.vocabulary.map(\.term),
                referenceDate: Date(),
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            for personMention in analysis.peopleMentions {
                memoryStore.upsertPersonMention(personMention, rawText: trimmed, recordID: nil, date: Date())
            }
            for vocab in analysis.vocabularyCandidates {
                memoryStore.upsertVocabularyTerm(term: vocab.term, aliases: vocab.aliases, category: vocab.category, notes: vocab.notes, isPinned: false)
            }
            scheduleIdleModelUnload()
        } catch {
            NSLog("SpeakEasy saveTextMessage analysis error: \(error.localizedDescription)")
        }
    }

    func importLabFileAndProcess(_ url: URL) async {
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            setBanner("Ollama ist nicht erreichbar.")
            return
        }

        isAnalyzingRecords = true
        defer { isAnalyzingRecords = false }

        do {
            let ext = url.pathExtension.lowercased()
            let titleBase = url.deletingPathExtension().lastPathComponent
            let fullText: String
            let duration: Double

            if ["txt", "md", "json"].contains(ext) {
                fullText = try String(contentsOf: url, encoding: .utf8)
                duration = 0
                setBanner("Erstelle Laborbericht aus „\(titleBase)“…")
            } else {
                setBanner("Transkribiere Audio-Datei „\(url.lastPathComponent)“…")
                let loaded = try AudioRecorder.loadWAVChunksFromAudioFile(url)
                duration = loaded.duration
                fullText = try await transcriber.transcribe(
                    wavChunks: loaded.wavChunks,
                    model: settings.selectedModel,
                    baseURL: settings.ollamaBaseURL,
                    autoStartOllama: settings.autoStartOllama
                )
            }

            let report = try await intelligence.generateLabReport(
                title: titleBase,
                transcript: fullText,
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            let savedURL = recordsStore.saveLabReportMarkdown(
                title: titleBase,
                reportMarkdown: report,
                fullTranscript: fullText
            )
            let rec = recordsStore.addAutoTranscript(
                text: fullText,
                model: settings.selectedModel,
                durationSeconds: duration,
                attachments: [savedURL.lastPathComponent],
                attachmentPaths: [savedURL.path]
            )
            _ = recordsStore.markSavedExplicitly(id: rec.id)
            await analyzeRecord(id: rec.id)
            setBanner("Laborbericht gespeichert: \(savedURL.lastPathComponent) ✓")
            NSWorkspace.shared.open(savedURL)
        } catch {
            setBanner("Import fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func rollupDay(dateKey: String? = nil) async {
        let targetKey = dateKey ?? recordsStore.todayDayKey()
        let dayRecords = recordsStore.records(forDayKey: targetKey)
        guard !dayRecords.isEmpty else {
            setBanner("Für \(targetKey) liegen noch keine Aufzeichnungen vor.")
            return
        }
        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            setBanner("Ollama ist nicht erreichbar.")
            return
        }

        isRollingUpDays = true
        defer { isRollingUpDays = false }

        do {
            let rollup = try await intelligence.generateDailyRollup(
                dateKey: targetKey,
                records: dayRecords,
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
            _ = recordsStore.saveDailySummary(dateKey: targetKey, result: rollup, dayRecords: dayRecords)
            setBanner("Tagesbericht für \(targetKey) erstellt.")
        } catch {
            setBanner("Tageszusammenfassung fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func performIdeaSearch(query: String? = nil) async {
        let q = (query ?? ideaSearchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        ideaSearchQuery = q

        let ready = await transcriber.ensureOllamaRunning(baseURL: settings.ollamaBaseURL, autoStart: settings.autoStartOllama)
        guard ready else {
            setBanner("Ollama ist nicht erreichbar.")
            return
        }

        isSearchingIdeas = true
        defer { isSearchingIdeas = false }

        do {
            ideaSearchResponse = try await intelligence.searchIdeas(
                query: q,
                records: recordsStore.records,
                model: settings.selectedModel,
                baseURL: settings.ollamaBaseURL
            )
        } catch {
            setBanner("Ideensuche fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func toggleVoiceIdeaSearch() {
        if isVoiceSearching {
            stopVoiceIdeaSearch()
        } else {
            startVoiceIdeaSearch()
        }
    }

    private func startVoiceIdeaSearch() {
        guard phase != .recording, phase != .transcribing, !isVoiceSearching else { return }
        Task {
            do {
                try await recorder.startRecording()
                isVoiceSearching = true
                setBanner("Sprich deine Ideen-Suche ein und klicke erneut zum Suchen…")
            } catch {
                isVoiceSearching = false
                setBanner(error.localizedDescription)
            }
        }
    }

    private func stopVoiceIdeaSearch() {
        guard isVoiceSearching else { return }
        isVoiceSearching = false
        do {
            let (chunks, _) = try recorder.stopRecording()
            isSearchingIdeas = true
            Task {
                defer { isSearchingIdeas = false }
                do {
                    let spokenQuery = try await transcriber.transcribe(
                        wavChunks: chunks,
                        model: settings.selectedModel,
                        baseURL: settings.ollamaBaseURL,
                        autoStartOllama: settings.autoStartOllama
                    )
                    self.ideaSearchQuery = spokenQuery
                    await self.performIdeaSearch(query: spokenQuery)
                } catch {
                    self.setBanner("Sprachsuche fehlgeschlagen: \(error.localizedDescription)")
                }
            }
        } catch {
            setBanner(error.localizedDescription)
        }
    }

    func addCalendarReminder(
        recordID: UUID,
        reminder: CalendarReminderCandidate,
        calendarIdentifier: String
    ) async {
        let sourceRecord = recordsStore.records.first(where: { $0.id == recordID })
        let notes = """
        \(reminder.spokenExcerpt)

        ---
        Gesprochen am: \(sourceRecord?.createdAt.formatted(date: .abbreviated, time: .shortened) ?? "")
        Volltext: \(sourceRecord?.text ?? "")
        """

        do {
            let result = try await calendarManager.createEvent(
                title: reminder.title,
                isoDate: reminder.isoDate,
                timeString: reminder.timeString,
                isAllDay: reminder.isAllDay,
                notes: notes,
                calendarIdentifier: calendarIdentifier
            )
            recordsStore.markReminderAdded(
                recordID: recordID,
                reminderID: reminder.id,
                calendarName: result.calendarTitle,
                eventIdentifier: result.eventID
            )
            setBanner("Termin „\(reminder.title)“ in „\(result.calendarTitle)“ eingetragen ✓")
        } catch {
            setBanner(error.localizedDescription)
        }
    }

    func unloadModelFromMemoryNow() async {
        idleUnloadTask?.cancel()
        await transcriber.unloadModel(model: settings.selectedModel, baseURL: settings.ollamaBaseURL)
        setBanner("Gemma-Arbeitsspeicher wurde freigegeben ✓")
    }

    func scheduleIdleModelUnload(afterSeconds: TimeInterval = 90) {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(afterSeconds))
            guard !Task.isCancelled, let self else { return }
            guard self.phase == .idle, !self.isVoiceSearching, !self.isSearchingIdeas, !self.isRollingUpDays else {
                self.scheduleIdleModelUnload(afterSeconds: 45)
                return
            }
            await self.transcriber.unloadModel(
                model: self.settings.selectedModel,
                baseURL: self.settings.ollamaBaseURL
            )
        }
    }

    private func setBanner(_ message: String) {
        statusBannerMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            if self?.statusBannerMessage == message {
                self?.statusBannerMessage = nil
            }
        }
    }

    private func reportError(_ message: String) {
        lastErrorMessage = message
        errorFlashCounter += 1
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "SpeakEasy"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
