@preconcurrency import ActivityKit
import Combine
import Foundation
import SwiftUI
import UIKit
import WidgetKit

enum MainTab: Hashable {
    case record
    case reports
    case macSync
}

@MainActor
final class iOSAppController: ObservableObject {
    static let shared = iOSAppController()

    @Published var selectedTab: MainTab = .record
    @Published var selectedMode: RecordingMode = .quickDictate
    @Published var isTranscribingQuick = false
    @Published var isProcessingSession = false
    @Published var quickFeedbackMessage: String?
    @Published var errorMessage: String?
    @Published var sessionTitleInput: String = ""
    @Published var sharedLatestText: String = ""
    @Published var sharedLatestSource: String = ""

    @AppStorage("autoMacSyncEnabled") var autoMacSyncEnabled: Bool = true
    @AppStorage("macManualHost") var macManualHost: String = ""

    let recorder = LabAudioRecorder()
    let storage = iOSStorageManager()
    let macSync = MacSyncClient()
    private let processor = OnDeviceSpeechProcessor()
    private var cancellables = Set<AnyCancellable>()
    private var isFlushingQueue = false
    private var currentLiveActivity: Activity<SpeakEasyRecordingAttributes>?

    private var quickRootURL: URL {
        storage.documentsURL.appendingPathComponent(".QuickAudio", isDirectory: true)
    }

    init() {
        macSync.manualHostPort = macManualHost
        sharedLatestText = storage.quickNotes.first?.text ?? ""
        sharedLatestSource = storage.quickNotes.first != nil ? "iPhone" : ""

        macSync.$isConnected
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in
                guard let self, connected else { return }
                Task {
                    await self.refreshSharedClipboard()
                    if self.autoMacSyncEnabled {
                        await self.flushPendingSyncToMac()
                    }
                }
            }
            .store(in: &cancellables)

        macSync.startBrowsing(timeoutSeconds: 10.0)
        Task { await cleanUpStaleLiveActivitiesIfNotRecording() }
        WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
    }

    func handleScenePhaseChanged(_ phase: ScenePhase) {
        macSync.manualHostPort = macManualHost
        if phase == .active {
            recorder.setForegroundMeteringActive(true)
            macSync.startBrowsing(timeoutSeconds: 12.0)
            Task {
                await refreshSharedClipboard()
                if autoMacSyncEnabled && macSync.isConnected {
                    await flushPendingSyncToMac()
                }
            }
        } else {
            recorder.setForegroundMeteringActive(false)
            macSync.stopBrowsing()
        }
    }

    // MARK: - Deep Links from Home Screen Widget

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "speakeasy" else { return }
        let action = (url.host ?? url.pathComponents.last ?? "").lowercased()
        switch action {
        case "start-quick", "toggle-record":
            selectedTab = .record
            selectedMode = .quickDictate
            if !recorder.isRecording {
                Task { await startQuickDictate() }
            }
        case "start-lab", "start-session":
            selectedTab = .record
            selectedMode = .labPractical
            if !recorder.isRecording {
                Task { await startLongRecording() }
            }
        default:
            break
        }
    }

    // MARK: - Shared Clipboard (Always Takes Strictly Newest Mac or iPhone Entry)

    func refreshSharedClipboard() async {
        guard let remote = await macSync.fetchLatestMacClipboard() else { return }
        let localNewest = storage.quickNotes.first
        let localTs = localNewest?.createdAt.timeIntervalSince1970 ?? 0

        if !remote.text.isEmpty && remote.timestamp >= localTs {
            sharedLatestText = remote.text
            sharedLatestSource = remote.source == "iphone" ? "iPhone → Mac" : "MacBook"
        } else if let local = localNewest, !local.text.isEmpty {
            sharedLatestText = local.text
            sharedLatestSource = "iPhone"
        }
    }

    func copyLatestSharedClipboard() async {
        await refreshSharedClipboard()
        let text = sharedLatestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            quickFeedbackMessage = "Noch kein Text im Clipboard"
            return
        }
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        quickFeedbackMessage = "Aktuellstes kopiert ✓"
    }

    // MARK: - Quick Record -> Auto-Send to MacBook + Local Fallback

    func toggleQuickDictateFromWidget() async {
        selectedMode = .quickDictate
        await toggleActiveRecording()
    }

    func toggleLabFromWidget() async {
        selectedMode = .labPractical
        await toggleActiveRecording()
    }

    private func startLiveActivity(modeTitle: String, iconName: String, isLabMode: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let existing = currentLiveActivity
        currentLiveActivity = nil
        if let existing {
            Task { await existing.end(nil, dismissalPolicy: .immediate) }
        }
        let attrs = SpeakEasyRecordingAttributes(sessionID: UUID().uuidString)
        let state = SpeakEasyRecordingAttributes.ContentState(
            modeTitle: modeTitle,
            iconName: iconName,
            statusText: "Aufnahme läuft",
            startedAt: Date(),
            isRecording: true,
            isPaused: false,
            isLabMode: isLabMode,
            chunkCount: 1
        )
        let content = ActivityContent(state: state, staleDate: nil)
        currentLiveActivity = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
    }

    private func updateLiveActivity(modeTitle: String, iconName: String, statusText: String, isRecording: Bool, isPaused: Bool = false, isLabMode: Bool = false) {
        WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
        guard let activity = currentLiveActivity else { return }
        let currentStart = activity.content.state.startedAt
        let newState = SpeakEasyRecordingAttributes.ContentState(
            modeTitle: modeTitle,
            iconName: iconName,
            statusText: statusText,
            startedAt: isPaused ? currentStart : Date().addingTimeInterval(-recorder.currentActiveDuration),
            isRecording: isRecording,
            isPaused: isPaused,
            isLabMode: isLabMode,
            chunkCount: max(1, recorder.chunkCount)
        )
        Task {
            await activity.update(ActivityContent(state: newState, staleDate: nil))
        }
    }

    private func finishLiveActivity(modeTitle: String, iconName: String, statusText: String, isLabMode: Bool = false) {
        WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
        guard let activity = currentLiveActivity else { return }
        currentLiveActivity = nil
        let currentStart = activity.content.state.startedAt
        let doneState = SpeakEasyRecordingAttributes.ContentState(
            modeTitle: modeTitle,
            iconName: iconName,
            statusText: statusText,
            startedAt: currentStart,
            isRecording: false,
            isPaused: false,
            isLabMode: isLabMode,
            chunkCount: max(1, recorder.chunkCount)
        )
        Task {
            await activity.end(ActivityContent(state: doneState, staleDate: nil), dismissalPolicy: .after(.now + 5.0))
        }
    }

    func copyLatestFromLiveActivity() async {
        await copyLatestSharedClipboard()
    }

    func stopFromWidgetOrLiveActivity() async {
        if recorder.isRecording {
            await toggleActiveRecording()
        } else {
            await cleanUpStaleLiveActivitiesIfNotRecording()
            WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
        }
    }

    func cleanUpStaleLiveActivitiesIfNotRecording() async {
        guard !recorder.isRecording else { return }
        currentLiveActivity = nil
        for act in Activity<SpeakEasyRecordingAttributes>.activities {
            await act.end(nil, dismissalPolicy: .immediate)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "SpeakEasyQuickWidget")
    }

    func toggleActiveRecording() async {
        errorMessage = nil
        if recorder.isRecording {
            if recorder.activeMode == .quickDictate {
                await stopAndTranscribeQuick()
            } else {
                await stopAndProcessLongSession()
            }
        } else {
            if selectedMode == .quickDictate {
                await startQuickDictate()
            } else {
                await startLongRecording()
            }
        }
    }

    private func startQuickDictate() async {
        guard !isTranscribingQuick else { return }
        quickFeedbackMessage = nil
        do {
            try FileManager.default.createDirectory(at: quickRootURL, withIntermediateDirectories: true)
            startLiveActivity(modeTitle: "Schnelldiktat", iconName: "mic.fill", isLabMode: false)
            try await recorder.start(mode: .quickDictate, sessionsRootURL: quickRootURL)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            finishLiveActivity(modeTitle: "Schnelldiktat", iconName: "mic.fill", statusText: "Start fehlgeschlagen")
            errorMessage = error.localizedDescription
        }
    }

    private func stopAndTranscribeQuick() async {
        isTranscribingQuick = true
        defer { isTranscribingQuick = false }
        updateLiveActivity(modeTitle: "Schnelldiktat", iconName: "mic.fill", statusText: "Übertrage ans MacBook…", isRecording: false)

        do {
            let result = try recorder.stop()
            guard let firstChunk = result.chunkRelativePaths.first else {
                throw LabRecorderError.emptyRecording
            }
            let audioURL = result.folderURL.appendingPathComponent(firstChunk)

            let relSaved = ".QuickAudio/\(result.sessionID.uuidString)/\(firstChunk)"

            var finalText = ""
            var synced = false

            // 1. Mac-First (battery saver): send audio directly to Mac Gemma 4 WITHOUT running iPhone Neural Engine when reachable!
            if autoMacSyncEnabled {
                if await macSync.ensureEndpointForSync(allowPeerToPeerFallback: true),
                   let macText = await macSync.sendQuickClip(
                       id: result.sessionID,
                       text: "",
                       audioURL: audioURL,
                       duration: result.duration
                   ), !macText.isEmpty {
                    finalText = macText
                    synced = true
                }
            }

            // 2. Offline fallback only: transcribe on iPhone when Mac wasn't reachable, then delete audio right away
            if !synced {
                finalText = ((try? await processor.transcribeQuickClip(audioURL: audioURL)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            guard !finalText.isEmpty else {
                quickFeedbackMessage = synced ? "Keine Sprache erkannt" : "Lokal gespeichert (wartet auf MacBook)"
                finishLiveActivity(
                    modeTitle: "Schnelldiktat",
                    iconName: "mic.fill",
                    statusText: synced ? "Keine Sprache erkannt" : "Für Mac gespeichert ✓"
                )
                if synced {
                    try? FileManager.default.removeItem(at: result.folderURL)
                } else {
                    let queuedNote = QuickNote(
                        id: result.sessionID,
                        text: "(Audio wartet auf Mac-Transkription)",
                        kind: .diktat,
                        durationSeconds: result.duration,
                        audioRelativePath: relSaved,
                        syncedToMac: false
                    )
                    storage.addQuickNote(queuedNote)
                }
                return
            }

            let detectedKind = processor.detectSessionKind(in: finalText)
            let effectiveKind: iOSSessionKind = (detectedKind == .labor && finalText.count < 80 && !finalText.lowercased().contains("labor"))
                ? .diktat : detectedKind

            let note = QuickNote(
                id: result.sessionID,
                text: finalText,
                kind: effectiveKind,
                durationSeconds: result.duration,
                audioRelativePath: relSaved,
                syncedToMac: synced
            )
            storage.addQuickNote(note)
            // Always delete raw audio immediately once text has been transcribed!
            storage.purgeAudioForQuickNote(id: note.id)

            sharedLatestText = finalText
            sharedLatestSource = synced ? "MacBook + iPhone" : "iPhone"
            UIPasteboard.general.string = finalText
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            quickFeedbackMessage = synced ? "Auf Mac & iPhone kopiert ✓" : "Kopiert & Audio gelöscht ✓"
            finishLiveActivity(
                modeTitle: "Schnelldiktat",
                iconName: "mic.fill",
                statusText: synced ? "Auf Mac & iPhone kopiert ✓" : "Kopiert ✓"
            )
        } catch {
            finishLiveActivity(modeTitle: "Schnelldiktat", iconName: "mic.fill", statusText: "Gestoppt")
            errorMessage = error.localizedDescription
        }
    }

    func copyText(_ text: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        quickFeedbackMessage = "In Zwischenablage kopiert ✓"
    }

    // MARK: - Long Session Mode (Labor / Vorlesung / Meeting)

    func startLongRecording() async {
        guard !isProcessingSession else { return }
        do {
            startLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", isLabMode: true)
            try await recorder.start(mode: .labPractical, sessionsRootURL: storage.labFolderURL)
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        } catch {
            finishLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", statusText: "Start fehlgeschlagen", isLabMode: true)
            errorMessage = error.localizedDescription
        }
    }

    func togglePauseLongRecording() async {
        guard recorder.isRecording, recorder.activeMode == .labPractical else { return }
        if recorder.isPaused {
            do {
                try recorder.resume()
                updateLiveActivity(
                    modeTitle: "Labor / Meeting",
                    iconName: "flask.fill",
                    statusText: "Aufnahme läuft",
                    isRecording: true,
                    isPaused: false,
                    isLabMode: true
                )
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            recorder.pause()
            updateLiveActivity(
                modeTitle: "Labor / Meeting",
                iconName: "flask.fill",
                statusText: "Pausiert",
                isRecording: true,
                isPaused: true,
                isLabMode: true
            )
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    func addBookmark() {
        recorder.addBookmark()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    func stopAndProcessLongSession() async {
        updateLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", statusText: "Sende ans MacBook…", isRecording: false)
        do {
            let result = try recorder.stop()
            let trimmedTitle = sessionTitleInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultTitle = "Aufnahme \(Date().formatted(date: .abbreviated, time: .shortened))"
            let sessionTitle = trimmedTitle.isEmpty ? defaultTitle : trimmedTitle
            sessionTitleInput = ""

            var session = LabSession(
                id: result.sessionID,
                title: sessionTitle,
                kind: .labor,
                durationSeconds: result.duration,
                audioChunkRelativePaths: result.chunkRelativePaths,
                bookmarkTimestamps: result.bookmarks,
                summaryReportMarkdown: autoMacSyncEnabled
                    ? "Wird direkt ans MacBook übertragen & dort mit Gemma 4 ausgewertet…"
                    : "Aufnahme gespeichert (\(result.chunkRelativePaths.count) Blöcke). Sobald dein MacBook im WLAN ist oder über „Offline auf iPhone auswerten“ startbar.",
                fullTranscriptText: "",
                isProcessed: false,
                syncedToMac: false
            )
            storage.addLabSession(session)
            selectedTab = .reports

            if autoMacSyncEnabled {
                if await macSync.ensureEndpointForSync(allowPeerToPeerFallback: true) {
                    isProcessingSession = true
                    defer { isProcessingSession = false }
                    if let macResult = await macSync.sendLongSession(session, folderURL: result.folderURL) {
                        applyMacSessionResult(macResult, to: &session)
                        storage.updateLabSession(session)
                        // Delete raw .m4a chunks right away after Mac returns the transcript!
                        storage.purgeAudioForLabSession(id: session.id)
                        sharedLatestText = session.summaryReportMarkdown
                        sharedLatestSource = "iPhone → Mac"
                        quickFeedbackMessage = "Ausgewertet & Audio gelöscht ✓"
                        finishLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", statusText: "Auf Mac ausgewertet ✓")
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        return
                    }
                }
            }

            session.summaryReportMarkdown = "Audio gespeichert (\(result.chunkRelativePaths.count) Blöcke). Wird automatisch ans MacBook übertragen & dort ausgewertet, sobald ihr verbunden seid (danach wird die Audiodatei automatisch gelöscht)."
            storage.updateLabSession(session)
            quickFeedbackMessage = "Audio zwischengespeichert (wartet auf Mac) ✓"
            finishLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", statusText: "Audio für Mac gespeichert ✓")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            finishLiveActivity(modeTitle: "Labor / Meeting", iconName: "flask.fill", statusText: "Gestoppt")
            errorMessage = error.localizedDescription
        }
    }

    func processSessionOfflineOnPhone(sessionID: UUID) async {
        guard !isProcessingSession,
              var session = storage.labSessions.first(where: { $0.id == sessionID }) else { return }
        isProcessingSession = true
        defer { isProcessingSession = false }

        do {
            let folderURL = storage.sessionFolderURL(for: session)
            let processed = try await processor.processLongSession(
                folderURL: folderURL,
                chunkRelativePaths: session.audioChunkRelativePaths,
                bookmarks: session.bookmarkTimestamps,
                macOllamaURL: nil
            )
            session.kind = processed.kind
            session.instituteOrContext = processed.instituteOrContext
            session.summaryReportMarkdown = processed.reportMarkdown
            session.fullTranscriptText = processed.fullTranscript
            session.isProcessed = true
            storage.updateLabSession(session)
            // Delete raw .m4a chunks now that text & report are saved
            storage.purgeAudioForLabSession(id: session.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncSingleSessionToMacNow(sessionID: UUID) async {
        guard !isProcessingSession,
              var session = storage.labSessions.first(where: { $0.id == sessionID }) else { return }
        _ = await macSync.ensureEndpointForSync(allowPeerToPeerFallback: true)
        isProcessingSession = true
        defer { isProcessingSession = false }

        let folderURL = storage.sessionFolderURL(for: session)
        if let macResult = await macSync.sendLongSession(session, folderURL: folderURL) {
            applyMacSessionResult(macResult, to: &session)
            storage.updateLabSession(session)
            storage.purgeAudioForLabSession(id: session.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            errorMessage = "MacBook momentan nicht erreichbar. Sobald ihr verbunden seid, wird automatisch synchronisiert."
        }
    }

    private func applyMacSessionResult(_ res: MacSessionSyncResult, to session: inout LabSession) {
        let lowerCat = res.category.lowercased()
        if lowerCat.contains("vorlesung") {
            session.kind = .vorlesung
        } else if lowerCat.contains("meeting") {
            session.kind = .meeting
        } else if lowerCat.contains("labor") {
            session.kind = .labor
        }
        if !res.title.isEmpty {
            session.title = res.title
        }
        if !res.reportMarkdown.isEmpty {
            session.summaryReportMarkdown = res.reportMarkdown
        }
        if !res.fullTranscript.isEmpty {
            session.fullTranscriptText = res.fullTranscript
        }
        session.isProcessed = true
        session.syncedToMac = true
    }

    // MARK: - Auto-Flush Queued Items Once MacBook Reconnects

    func flushPendingSyncToMac() async {
        guard !isFlushingQueue else { return }
        isFlushingQueue = true
        defer { isFlushingQueue = false }

        for note in storage.quickNotes where !note.syncedToMac {
            let audioURL = note.audioRelativePath.map { storage.documentsURL.appendingPathComponent($0) }
            let textHint = note.text.hasPrefix("(Audio wartet") ? "" : note.text
            if let refined = await macSync.sendQuickClip(
                id: note.id,
                text: textHint,
                audioURL: audioURL,
                duration: note.durationSeconds
            ) {
                storage.updateQuickNote(id: note.id, text: refined, syncedToMac: true)
                storage.purgeAudioForQuickNote(id: note.id)
            }
        }

        for var session in storage.labSessions where !session.syncedToMac {
            let folderURL = storage.sessionFolderURL(for: session)
            if let macResult = await macSync.sendLongSession(session, folderURL: folderURL) {
                applyMacSessionResult(macResult, to: &session)
                storage.updateLabSession(session)
                storage.purgeAudioForLabSession(id: session.id)
            }
        }
    }
}
