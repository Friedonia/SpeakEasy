import Foundation
import UIKit

@MainActor
final class iOSStorageManager: ObservableObject {
    @Published private(set) var quickNotes: [QuickNote] = []
    @Published private(set) var labSessions: [LabSession] = []

    let documentsURL: URL
    let labFolderURL: URL
    let quickNotesJSONURL: URL
    let labSessionsJSONURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.documentsURL = docs
        self.labFolderURL = docs.appendingPathComponent("Laborberichte", isDirectory: true)
        self.quickNotesJSONURL = docs.appendingPathComponent("quick_notes.json")
        self.labSessionsJSONURL = docs.appendingPathComponent("lab_sessions.json")

        try? FileManager.default.createDirectory(at: labFolderURL, withIntermediateDirectories: true)
        load()
        purgeAlreadyTranscribedAudioFiles()
    }

    /// Deletes raw .m4a audio files after transcription/sync so the iPhone stores lightweight text only.
    func purgeAudioForQuickNote(id: UUID) {
        guard let idx = quickNotes.firstIndex(where: { $0.id == id }) else { return }
        if let rel = quickNotes[idx].audioRelativePath {
            let fileURL = documentsURL.appendingPathComponent(rel)
            let sessionFolder = fileURL.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: fileURL)
            if sessionFolder.lastPathComponent != ".QuickAudio" {
                try? FileManager.default.removeItem(at: sessionFolder)
            }
        }
        quickNotes[idx].audioRelativePath = nil
        persist()
    }

    /// Deletes all .m4a chunks for a processed & synced Lab/Lecture/Meeting session while preserving text reports.
    func purgeAudioForLabSession(id: UUID) {
        guard let idx = labSessions.firstIndex(where: { $0.id == id }) else { return }
        let folder = sessionFolderURL(for: labSessions[idx])
        for rel in labSessions[idx].audioChunkRelativePaths {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(rel))
        }
        if let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let audioExts: Set<String> = ["m4a", "wav", "caf", "aac", "mp3"]
            for u in contents where audioExts.contains(u.pathExtension.lowercased()) {
                try? FileManager.default.removeItem(at: u)
            }
        }
        labSessions[idx].audioChunkRelativePaths = []
        persist()
    }

    func purgeAlreadyTranscribedAudioFiles(maxAgeSeconds: TimeInterval = 24 * 3600) {
        let now = Date()
        let fm = FileManager.default
        let audioExts: Set<String> = ["m4a", "wav", "caf", "aac", "mp3", "mp4"]

        for note in quickNotes {
            let expired = now.timeIntervalSince(note.createdAt) > maxAgeSeconds
            let transcribed = note.syncedToMac || (!note.text.isEmpty && !note.text.hasPrefix("(Audio wartet"))
            if note.audioRelativePath != nil && (transcribed || expired) {
                purgeAudioForQuickNote(id: note.id)
                if expired && !transcribed,
                   let idx = quickNotes.firstIndex(where: { $0.id == note.id }) {
                    quickNotes[idx].text = "(Audio nach 24h automatisch gelöscht)"
                    persist()
                }
            }
        }
        for session in labSessions {
            let expired = now.timeIntervalSince(session.createdAt) > maxAgeSeconds
            if !session.audioChunkRelativePaths.isEmpty && (session.syncedToMac || session.isProcessed || expired) {
                purgeAudioForLabSession(id: session.id)
                if expired && !session.isProcessed && !session.syncedToMac,
                   let idx = labSessions.firstIndex(where: { $0.id == session.id }) {
                    labSessions[idx].summaryReportMarkdown = "Audio nach 24h automatisch gelöscht (Speicherschutz)."
                    persist()
                }
            }
        }

        // Sweep any orphaned or >24h audio files inside .QuickAudio or Laborberichte folders
        let pendingQuickIDs = Set(quickNotes.filter { !$0.syncedToMac && now.timeIntervalSince($0.createdAt) <= maxAgeSeconds }.map { $0.id.uuidString })
        let quickRoot = documentsURL.appendingPathComponent(".QuickAudio", isDirectory: true)
        if let quickDirs = try? fm.contentsOfDirectory(at: quickRoot, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]) {
            for dir in quickDirs {
                let vals = try? dir.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                let dirDate = vals?.contentModificationDate ?? vals?.creationDate ?? now
                if !pendingQuickIDs.contains(dir.lastPathComponent) || now.timeIntervalSince(dirDate) > maxAgeSeconds {
                    try? fm.removeItem(at: dir)
                }
            }
        }

        let pendingLabIDs = Set(labSessions.filter { !$0.syncedToMac && !$0.isProcessed && now.timeIntervalSince($0.createdAt) <= maxAgeSeconds }.map { $0.id.uuidString })
        if let labDirs = try? fm.contentsOfDirectory(at: labFolderURL, includingPropertiesForKeys: nil) {
            for dir in labDirs {
                if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]) {
                    for u in files where audioExts.contains(u.pathExtension.lowercased()) {
                        let vals = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                        let fDate = vals?.contentModificationDate ?? vals?.creationDate ?? now
                        if !pendingLabIDs.contains(dir.lastPathComponent) || now.timeIntervalSince(fDate) > maxAgeSeconds {
                            try? fm.removeItem(at: u)
                        }
                    }
                }
            }
        }
    }

    func addQuickNote(_ note: QuickNote) {
        quickNotes.insert(note, at: 0)
        persist()
    }

    func updateQuickNote(id: UUID, text: String, syncedToMac: Bool) {
        guard let idx = quickNotes.firstIndex(where: { $0.id == id }) else { return }
        quickNotes[idx].text = text
        quickNotes[idx].syncedToMac = syncedToMac
        persist()
    }

    func markLabSessionSynced(id: UUID) {
        guard let idx = labSessions.firstIndex(where: { $0.id == id }) else { return }
        labSessions[idx].syncedToMac = true
        persist()
    }

    func addLabSession(_ session: LabSession) {
        labSessions.insert(session, at: 0)
        exportSessionFiles(for: session)
        persist()
    }

    func updateLabSession(_ session: LabSession) {
        guard let idx = labSessions.firstIndex(where: { $0.id == session.id }) else { return }
        labSessions[idx] = session
        exportSessionFiles(for: session)
        persist()
    }

    func sessionFolderURL(for session: LabSession) -> URL {
        labFolderURL.appendingPathComponent(session.id.uuidString, isDirectory: true)
    }

    func exportURLForMacTransfer(session: LabSession) -> URL {
        let folder = sessionFolderURL(for: session)
        exportSessionFiles(for: session)
        return folder.appendingPathComponent("\(safeFilename(session.kind.rawValue))_\(safeFilename(session.title)).md")
    }

    func exportAllShareItems(session: LabSession) -> [URL] {
        let folder = sessionFolderURL(for: session)
        exportSessionFiles(for: session)
        var items: [URL] = [
            folder.appendingPathComponent("\(safeFilename(session.kind.rawValue))_\(safeFilename(session.title)).md"),
            folder.appendingPathComponent("Volltext.txt")
        ]
        for rel in session.audioChunkRelativePaths {
            let u = folder.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: u.path) {
                items.append(u)
            }
        }
        return items
    }

    private func exportSessionFiles(for session: LabSession) {
        let folder = sessionFolderURL(for: session)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fullText = session.fullTranscriptText
        let reportContent = """
        # [\(session.kind.rawValue)] \(session.title)
        Datum: \(session.createdAt.formatted(date: .abbreviated, time: .shortened))
        Dauer: \(LabSession.formatTimestamp(session.durationSeconds))
        \(session.instituteOrContext.isEmpty ? "" : "Kontext / Institut: \(session.instituteOrContext)\n")
        \(session.summaryReportMarkdown)

        ---

        ## Vollständiges Wortprotokoll

        \(fullText)
        """

        let mdURL = folder.appendingPathComponent("\(safeFilename(session.kind.rawValue))_\(safeFilename(session.title)).md")
        let txtURL = folder.appendingPathComponent("Volltext.txt")
        try? reportContent.write(to: mdURL, atomically: true, encoding: .utf8)
        try? fullText.write(to: txtURL, atomically: true, encoding: .utf8)
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let qData = try? Data(contentsOf: quickNotesJSONURL),
           let decodedQ = try? decoder.decode([QuickNote].self, from: qData) {
            quickNotes = decodedQ.sorted { $0.createdAt > $1.createdAt }
        }
        if let lData = try? Data(contentsOf: labSessionsJSONURL),
           let decodedL = try? decoder.decode([LabSession].self, from: lData) {
            labSessions = decodedL.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let qData = try? encoder.encode(quickNotes) {
            try? qData.write(to: quickNotesJSONURL, options: .atomic)
        }
        if let lData = try? encoder.encode(labSessions) {
            try? lData.write(to: labSessionsJSONURL, options: .atomic)
        }
    }

    private func safeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<> ")
        let clean = raw.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: "_")
        return clean.isEmpty ? "Bericht" : clean
    }
}
