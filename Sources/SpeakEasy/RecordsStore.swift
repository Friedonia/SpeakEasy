import AppKit
import Foundation

@MainActor
final class RecordsStore: ObservableObject {
    @Published private(set) var records: [TranscriptRecord] = []
    @Published private(set) var dailySummaries: [DailySummaryDoc] = []

    let directoryURL: URL
    let attachmentsDirectoryURL: URL
    let dailySummariesDirectoryURL: URL
    let ideasDirectoryURL: URL
    let archiveDirectoryURL: URL
    let labReportsDirectoryURL: URL
    let textFileURL: URL
    let jsonFileURL: URL
    let dailySummariesJSONURL: URL

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(directoryURL: URL? = nil) {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        let dir = directoryURL ?? docsDir.appendingPathComponent("SpeakEasy", isDirectory: true)
        self.directoryURL = dir
        self.attachmentsDirectoryURL = dir.appendingPathComponent("attachments", isDirectory: true)
        self.dailySummariesDirectoryURL = dir.appendingPathComponent("Tagesberichte", isDirectory: true)
        self.ideasDirectoryURL = dir.appendingPathComponent("Ideen", isDirectory: true)
        self.archiveDirectoryURL = dir.appendingPathComponent("Archiv", isDirectory: true)
        self.labReportsDirectoryURL = dir.appendingPathComponent("Laborberichte", isDirectory: true)
        self.textFileURL = dir.appendingPathComponent("records.txt")
        self.jsonFileURL = dir.appendingPathComponent("records.json")
        self.dailySummariesJSONURL = dir.appendingPathComponent("daily_summaries.json")

        ensureDirectoryExists()
        load()
        syncTextFile()
        syncCategoryMarkdownFiles()
    }

    var allCategories: [String] {
        let cats = records.compactMap(\.category).filter { !$0.isEmpty }
        return Array(Set(cats)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var calendarEntries: [(record: TranscriptRecord, reminder: CalendarReminderCandidate)] {
        var pairs: [(record: TranscriptRecord, reminder: CalendarReminderCandidate)] = []
        for rec in records {
            for rem in rec.extractedReminders {
                pairs.append((rec, rem))
            }
        }
        return pairs.sorted { a, b in
            let ka = "\(a.reminder.isoDate) \(a.reminder.timeString ?? "00:00")"
            let kb = "\(b.reminder.isoDate) \(b.reminder.timeString ?? "00:00")"
            return ka < kb
        }
    }

    @discardableResult
    func addAutoTranscript(
        text: String,
        model: String,
        durationSeconds: Double,
        attachments: [String] = [],
        attachmentPaths: [String] = []
    ) -> TranscriptRecord {
        let record = TranscriptRecord(
            text: text,
            model: model,
            durationSeconds: durationSeconds,
            savedExplicitly: false,
            attachments: attachments,
            attachmentPaths: attachmentPaths
        )
        records.insert(record, at: 0)
        persistAll()
        return record
    }

    @discardableResult
    func markSavedExplicitly(id: UUID, attachments: [String] = [], attachmentPaths: [String] = []) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            return false
        }
        records[index].savedExplicitly = true
        appendAttachments(at: index, attachments: attachments, attachmentPaths: attachmentPaths)
        persistAll()
        return true
    }

    func attachFiles(to id: UUID, attachments: [String], attachmentPaths: [String]) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        appendAttachments(at: index, attachments: attachments, attachmentPaths: attachmentPaths)
        persistAll()
    }

    func applyAnalysis(_ analysis: RecordAnalysisResult, to id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].title = analysis.title
        records[index].summary = analysis.summary
        records[index].category = analysis.category
        records[index].isAnalyzed = true

        // Preserve any reminders already marked as added to macOS Calendar
        let existingAdded = Dictionary(
            uniqueKeysWithValues: records[index].extractedReminders.compactMap { rem -> (String, (String, String?))? in
                guard let calName = rem.addedToCalendarName else { return nil }
                return ("\(rem.isoDate)|\(rem.title)", (calName, rem.eventIdentifier))
            }
        )
        records[index].extractedReminders = analysis.reminders.map { rem in
            var copy = rem
            if let prev = existingAdded["\(rem.isoDate)|\(rem.title)"] {
                copy.addedToCalendarName = prev.0
                copy.eventIdentifier = prev.1
            }
            return copy
        }

        persistAll()
    }

    func markReminderAdded(recordID: UUID, reminderID: UUID, calendarName: String, eventIdentifier: String) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }),
              let remIdx = records[rIdx].extractedReminders.firstIndex(where: { $0.id == reminderID }) else {
            return
        }
        records[rIdx].extractedReminders[remIdx].addedToCalendarName = calendarName
        records[rIdx].extractedReminders[remIdx].eventIdentifier = eventIdentifier
        persistAll()
    }

    func updateReminderDetails(recordID: UUID, reminderID: UUID, title: String, isoDate: String, timeString: String?, isAllDay: Bool) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }),
              let remIdx = records[rIdx].extractedReminders.firstIndex(where: { $0.id == reminderID }) else {
            return
        }
        records[rIdx].extractedReminders[remIdx].title = title
        records[rIdx].extractedReminders[remIdx].isoDate = isoDate
        records[rIdx].extractedReminders[remIdx].timeString = timeString
        records[rIdx].extractedReminders[remIdx].isAllDay = isAllDay
        persistAll()
    }

    func saveImageAttachment(_ image: NSImage, preferredName: String) -> String? {
        ensureDirectoryExists()
        let baseName = (preferredName as NSString).deletingPathExtension
        let safeBase = baseName.isEmpty ? "Bild" : baseName.replacingOccurrences(of: "/", with: "-")
        let stamp = Int(Date().timeIntervalSince1970)
        let targetURL = attachmentsDirectoryURL.appendingPathComponent("\(stamp)-\(safeBase).png")

        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            do {
                try png.write(to: targetURL, options: .atomic)
                return targetURL.path
            } catch {
                return nil
            }
        }
        return nil
    }

    func saveDailySummary(dateKey: String, result: DailyRollupResult, dayRecords: [TranscriptRecord]) -> DailySummaryDoc {
        ensureDirectoryExists()
        let mdURL = dailySummariesDirectoryURL.appendingPathComponent("\(dateKey).md")

        var mdLines: [String] = [
            "# Tagesbericht \(dateKey)",
            "",
            "## Gesamtzusammenfassung",
            result.overviewSummary,
            ""
        ]

        if !result.longTopicSummaries.isEmpty {
            mdLines.append("## Ausführliche Themen (separat verdichtet)")
            mdLines.append("")
            for topic in result.longTopicSummaries {
                mdLines.append("### \(topic.title) [\(topic.category)]")
                mdLines.append(topic.summary)
                mdLines.append("")
            }
        }

        let categoriesInDay = Dictionary(grouping: dayRecords) { $0.category ?? "Sonstiges" }
        mdLines.append("## Themen & Ideen des Tages (\(dayRecords.count) Aufnahmen)")
        mdLines.append("")
        for cat in categoriesInDay.keys.sorted() {
            mdLines.append("### \(cat)")
            for rec in categoriesInDay[cat] ?? [] {
                let title = rec.title ?? "Notiz"
                let body = rec.summary ?? rec.text
                mdLines.append("- **\(title):** \(body)")
            }
            mdLines.append("")
        }

        let mdText = mdLines.joined(separator: "\n")
        try? mdText.write(to: mdURL, atomically: true, encoding: .utf8)

        // Archive raw text lines for that day under Archiv/YYYY-MM-DD.txt
        let archiveURL = archiveDirectoryURL.appendingPathComponent("\(dateKey).txt")
        let rawLines = dayRecords.sorted(by: { $0.createdAt < $1.createdAt }).map { formatRawLine($0) }
        if !rawLines.isEmpty {
            try? (rawLines.joined(separator: "\n") + "\n").write(to: archiveURL, atomically: true, encoding: .utf8)
        }

        let doc = DailySummaryDoc(
            dateKey: dateKey,
            createdAt: Date(),
            overviewSummary: result.overviewSummary,
            longTopicSummaries: result.longTopicSummaries,
            markdownFilePath: mdURL.path,
            recordCount: dayRecords.count
        )

        dailySummaries.removeAll { $0.dateKey == dateKey }
        dailySummaries.insert(doc, at: 0)
        dailySummaries.sort { $0.dateKey > $1.dateKey }
        persistAll()
        return doc
    }

    func pendingPastDayKeys(referenceDate: Date = Date()) -> [String] {
        let todayKey = Self.dayKeyFormatter.string(from: referenceDate)
        let summarizedKeys = Set(dailySummaries.map(\.dateKey))
        let recordDayKeys = Set(records.map { Self.dayKeyFormatter.string(from: $0.createdAt) })
        return recordDayKeys
            .filter { $0 < todayKey && !summarizedKeys.contains($0) }
            .sorted()
    }

    func records(forDayKey dayKey: String) -> [TranscriptRecord] {
        records.filter { Self.dayKeyFormatter.string(from: $0.createdAt) == dayKey }
    }

    func todayDayKey(referenceDate: Date = Date()) -> String {
        Self.dayKeyFormatter.string(from: referenceDate)
    }

    func deleteRecord(id: UUID) {
        records.removeAll { $0.id == id }
        persistAll()
    }

    @discardableResult
    func updateRecordText(id: UUID, newText: String) -> String? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let old = records[index].text
        let cleaned = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != old else { return nil }
        records[index].text = cleaned
        persistAll()
        return old
    }

    func clearAll() {
        records.removeAll()
        persistAll()
    }

    private func appendAttachments(at index: Int, attachments: [String], attachmentPaths: [String]) {
        if !attachments.isEmpty {
            let existing = Set(records[index].attachments)
            for name in attachments where !existing.contains(name) {
                records[index].attachments.append(name)
            }
        }
        if !attachmentPaths.isEmpty {
            let existing = Set(records[index].attachmentPaths)
            for path in attachmentPaths where !existing.contains(path) {
                records[index].attachmentPaths.append(path)
            }
        }
    }

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: attachmentsDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: dailySummariesDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: ideasDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: archiveDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: labReportsDirectoryURL, withIntermediateDirectories: true)
    }

    func saveLabReportMarkdown(title: String, reportMarkdown: String, fullTranscript: String) -> URL {
        ensureDirectoryExists()
        let stamp = Self.dayKeyFormatter.string(from: Date())
        let safeTitle = safeFilename(title)
        let targetURL = labReportsDirectoryURL.appendingPathComponent("\(stamp)-\(safeTitle).md")
        let content = """
        # \(title)

        \(reportMarkdown)

        ---

        ## Vollständiges Wortprotokoll

        \(fullTranscript)
        """
        try? content.write(to: targetURL, atomically: true, encoding: .utf8)
        return targetURL
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if FileManager.default.fileExists(atPath: jsonFileURL.path),
           let data = try? Data(contentsOf: jsonFileURL),
           let decoded = try? decoder.decode([TranscriptRecord].self, from: data) {
            records = decoded.sorted { $0.createdAt > $1.createdAt }
        } else {
            records = []
        }

        if FileManager.default.fileExists(atPath: dailySummariesJSONURL.path),
           let sData = try? Data(contentsOf: dailySummariesJSONURL),
           let sDecoded = try? decoder.decode([DailySummaryDoc].self, from: sData) {
            dailySummaries = sDecoded.sorted { $0.dateKey > $1.dateKey }
        } else {
            dailySummaries = []
        }
    }

    private func persistAll() {
        ensureDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) {
            try? data.write(to: jsonFileURL, options: .atomic)
        }
        if let sData = try? encoder.encode(dailySummaries) {
            try? sData.write(to: dailySummariesJSONURL, options: .atomic)
        }
        syncTextFile()
        syncCategoryMarkdownFiles()
    }

    /// Keeps records.txt strictly bounded to max 1 day (today's active log); older days live in Tagesberichte/ and Archiv/
    private func syncTextFile() {
        ensureDirectoryExists()
        let todayKey = Self.dayKeyFormatter.string(from: Date())

        var lines: [String] = [
            "# SpeakEasy Transkripte — Aktiver Tag (\(todayKey))",
            "# Maximal 1 Tag Rohdaten hier; ältere Tage liegen zusammengefasst in Tagesberichte/ und roh in Archiv/",
            "# Format: [ISO-8601 Zeitstempel] [AUTO|SAVED] [Kategorie] [Modell | Dauer] Text",
            ""
        ]

        let todaysRecords = records
            .filter { Self.dayKeyFormatter.string(from: $0.createdAt) == todayKey }
            .sorted { $0.createdAt < $1.createdAt }

        for record in todaysRecords {
            lines.append(formatRawLine(record))
        }

        let content = lines.joined(separator: "\n") + "\n"
        try? content.write(to: textFileURL, atomically: true, encoding: .utf8)
    }

    private func syncCategoryMarkdownFiles() {
        ensureDirectoryExists()
        let grouped = Dictionary(grouping: records.filter { ($0.category ?? "").isEmpty == false }) { $0.category! }

        // Remove stale category files not in current set
        if let existing = try? FileManager.default.contentsOfDirectory(at: ideasDirectoryURL, includingPropertiesForKeys: nil) {
            let validNames = Set(grouped.keys.map { safeFilename($0) + ".md" })
            for url in existing where url.pathExtension == "md" && !validNames.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        for (category, items) in grouped {
            let fileURL = ideasDirectoryURL.appendingPathComponent(safeFilename(category) + ".md")
            var lines = ["# Kategorie: \(category)", ""]
            for rec in items.sorted(by: { $0.createdAt > $1.createdAt }) {
                let ts = Self.isoFormatter.string(from: rec.createdAt)
                let title = rec.title ?? "Notiz"
                let summary = rec.summary ?? rec.text
                lines.append("## \(title) (\(ts))")
                lines.append("**Zusammenfassung:** \(summary)")
                lines.append("")
                lines.append("> \(rec.text)")
                if !rec.attachments.isEmpty {
                    lines.append("")
                    lines.append("_Anhänge: \(rec.attachments.joined(separator: ", "))_")
                }
                lines.append("")
            }
            try? lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private func formatRawLine(_ record: TranscriptRecord) -> String {
        let timestamp = Self.isoFormatter.string(from: record.createdAt)
        let status = record.savedExplicitly ? "SAVED" : "AUTO"
        let cat = record.category ?? "Unkategorisiert"
        let duration = String(format: "%.1fs", record.durationSeconds)
        let cleanText = record.text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var line = "[\(timestamp)] [\(status)] [\(cat)] [\(record.model) | \(duration)] \(cleanText)"
        if !record.attachments.isEmpty {
            line += " [Anhänge: \(record.attachments.joined(separator: ", "))]"
        }
        return line
    }

    private func safeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return name.components(separatedBy: invalid).joined(separator: "-")
    }
}
