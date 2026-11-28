import Foundation

/// Persists personal jargon vocabulary, lecture/meeting sessions with 30-day archive condensation,
/// and the local People knowledge base ("Personen-Kartei") under ~/Documents/SpeakEasy/.
@MainActor
final class PersonalMemoryStore: ObservableObject {
    @Published private(set) var vocabulary: [PersonalVocabularyEntry] = []
    @Published private(set) var sessions: [StudyOrMeetingSession] = []
    @Published private(set) var people: [PersonCard] = []

    let directoryURL: URL
    let sessionsDirectoryURL: URL
    let peopleDirectoryURL: URL
    let vocabularyJSONURL: URL
    let vocabularyMarkdownURL: URL
    let sessionsJSONURL: URL
    let peopleJSONURL: URL

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(directoryURL: URL? = nil) {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        let dir = directoryURL ?? docsDir.appendingPathComponent("SpeakEasy", isDirectory: true)
        self.directoryURL = dir
        self.sessionsDirectoryURL = dir.appendingPathComponent("Sitzungen", isDirectory: true)
        self.peopleDirectoryURL = dir.appendingPathComponent("Personen", isDirectory: true)
        self.vocabularyJSONURL = dir.appendingPathComponent("woerterbuch.json")
        self.vocabularyMarkdownURL = dir.appendingPathComponent("Woerterbuch.md")
        self.sessionsJSONURL = dir.appendingPathComponent("sitzungen.json")
        self.peopleJSONURL = dir.appendingPathComponent("personen.json")

        ensureDirectories()
        load()
    }

    // MARK: - Hints for Transcription & Analysis Prompts

    func transcriptionHints() -> (terms: [String], aliases: [(alias: String, canonical: String)]) {
        // ONLY inject explicitly pinned jargon / user-corrected terms & verified people with real facts,
        // so stray auto-extracted noise never biases speech decoding.
        let pinnedVocab = vocabulary.filter(\.isPinned).sorted { $0.usageCount > $1.usageCount }
        var terms = pinnedVocab.prefix(12).map(\.term)
        for person in people where !person.factsAndNotes.isEmpty || !person.likesAndHighlights.isEmpty {
            terms.append(person.officialName)
            if terms.count >= 18 { break }
        }
        var seen = Set<String>()
        let uniqueTerms = terms.filter { t in
            let key = t.lowercased()
            return !key.isEmpty && seen.insert(key).inserted
        }

        var aliasPairs: [(String, String)] = []
        for entry in pinnedVocab {
            for alias in entry.aliases {
                aliasPairs.append((alias, entry.term))
            }
        }
        return (uniqueTerms, aliasPairs)
    }

    func existingPeoplePromptSummaries() -> [String] {
        people.prefix(50).map { p in
            let nickPart = p.nicknames.isEmpty ? "" : " (Spitznamen: \(p.nicknames.joined(separator: ", ")))"
            return "\(p.officialName)\(nickPart) [\(p.relationshipCategory)]"
        }
    }

    // MARK: - Ingestion from Local Gemma Analysis

    func ingestAnalysis(
        _ analysis: RecordAnalysisResult,
        rawText: String,
        durationSeconds: Double,
        recordID: UUID,
        timestamp: Date
    ) {
        for vocab in analysis.vocabularyCandidates {
            upsertVocabularyTerm(
                term: vocab.term,
                aliases: vocab.aliases,
                category: vocab.category,
                notes: vocab.notes,
                isPinned: false,
                date: timestamp
            )
        }

        let isMeetingOrLecture = (analysis.sessionKind == .meeting || analysis.sessionKind == .vorlesung || analysis.sessionKind == .labor)
        for personMention in analysis.peopleMentions {
            // Never auto-create brand-new stranger cards from background meeting/lecture chatter;
            // only attach mentions in sessions if the person already exists in the user's card file.
            if isMeetingOrLecture {
                let candidateNames = ([personMention.officialName] + personMention.nicknames)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let alreadyKnown = people.contains { card in candidateNames.contains { card.matchesName($0) } }
                guard alreadyKnown else { continue }
            }
            upsertPersonMention(personMention, rawText: rawText, recordID: recordID, date: timestamp)
        }

        if let kind = analysis.sessionKind {
            let cleanSummary = analysis.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = StudyOrMeetingSession(
                title: analysis.title,
                kind: kind,
                createdAt: timestamp,
                lastAccessedAt: timestamp,
                durationSeconds: durationSeconds,
                summary: cleanSummary.isEmpty ? analysis.title : cleanSummary,
                keyPoints: analysis.sessionKeyPoints,
                actionItems: analysis.sessionActionItems,
                participants: analysis.peopleMentions.map(\.officialName),
                rawTranscript: rawText,
                sourceRecordID: recordID
            )
            addOrUpdateSession(session)
        }

        persistAll()
    }

    // MARK: - Personal Vocabulary (Own Jargon Learner)

    private static let disallowedAutoVocab: Set<String> = [
        "und", "oder", "aber", "der", "die", "das", "ein", "eine", "einer", "ist", "sind", "war",
        "wir", "ihr", "sie", "ich", "man", "app", "ja", "nein", "okay", "gut", "hier", "dort",
        "absorption", "konzentration", "alexander", "alex"
    ]

    func upsertVocabularyTerm(
        term: String,
        aliases: [String] = [],
        category: String = "Jargon",
        notes: String = "",
        isPinned: Bool = true,
        date: Date = Date()
    ) {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanTerm.count >= 2 else { return }
        if !isPinned {
            let lower = cleanTerm.lowercased()
            if Self.disallowedAutoVocab.contains(lower) || cleanTerm.count < 4 {
                return
            }
        }

        if let idx = vocabulary.firstIndex(where: { $0.term.caseInsensitiveCompare(cleanTerm) == .orderedSame }) {
            vocabulary[idx].usageCount += 1
            vocabulary[idx].lastUsedAt = max(vocabulary[idx].lastUsedAt, date)
            if isPinned {
                vocabulary[idx].isPinned = true
                vocabulary[idx].term = cleanTerm
            }
            if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && vocabulary[idx].notes.isEmpty {
                vocabulary[idx].notes = notes
            }
            let mergedAliases = mergeUniqueStrings(existing: vocabulary[idx].aliases, incoming: aliases)
                .filter { $0.caseInsensitiveCompare(vocabulary[idx].term) != .orderedSame }
            vocabulary[idx].aliases = mergedAliases
        } else {
            let entry = PersonalVocabularyEntry(
                term: cleanTerm,
                aliases: mergeUniqueStrings(existing: [], incoming: aliases)
                    .filter { $0.caseInsensitiveCompare(cleanTerm) != .orderedSame },
                category: category.isEmpty ? "Jargon" : category,
                notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                usageCount: 1,
                lastUsedAt: date,
                isPinned: isPinned
            )
            vocabulary.insert(entry, at: 0)
        }
        vocabulary.sort {
            if $0.isPinned != $1.isPinned { return $0.isPinned && !$1.isPinned }
            return $0.usageCount > $1.usageCount
        }
        persistAll()
    }

    func learnCorrection(originalText: String, correctedText: String) {
        let oldWords = originalText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let newWords = correctedText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard oldWords.count == newWords.count else {
            persistAll()
            return
        }
        for (oldRaw, newRaw) in zip(oldWords, newWords) {
            let stripSet = CharacterSet.punctuationCharacters
            let oldClean = oldRaw.trimmingCharacters(in: stripSet)
            let newClean = newRaw.trimmingCharacters(in: stripSet)
            if oldClean != newClean, newClean.count >= 2, oldClean.count >= 2 {
                upsertVocabularyTerm(
                    term: newClean,
                    aliases: oldClean.caseInsensitiveCompare(newClean) == .orderedSame ? [] : [oldClean],
                    category: "Korrektur",
                    notes: "Automatisch aus Textkorrektur gelernt",
                    isPinned: true
                )
            }
        }
    }

    func deleteVocabularyEntry(id: UUID) {
        vocabulary.removeAll { $0.id == id }
        persistAll()
    }

    // MARK: - People Knowledge Base ("Personen-Kartei")

    func upsertPersonMention(
        _ mention: PersonMentionExtraction,
        rawText: String,
        recordID: UUID?,
        date: Date
    ) {
        let candidateNames = ([mention.officialName] + mention.nicknames)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let primaryName = candidateNames.first else { return }

        // Ignore random passing/background first names unless real facts, likes, birthday, or relationships are stated
        let hasSubstantiveDetail = !mention.facts.isEmpty
            || !mention.likes.isEmpty
            || !mention.knows.isEmpty
            || (mention.birthday?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || (!mention.relationship.isEmpty && mention.relationship != "Bekannte" && mention.excerpt.count >= 24)
        guard hasSubstantiveDetail else { return }

        let targetIndex = people.firstIndex { card in
            candidateNames.contains { card.matchesName($0) }
        }

        // Cap stored interaction rawText so massive 3-hour transcripts don't bloat personen.json
        let boundedRawText = rawText.count > 600 ? String(rawText.prefix(600)) + "…" : rawText
        let interaction = PersonInteractionEntry(
            date: date,
            source: recordID == nil ? "Text / Nachricht" : "Sprachnotiz",
            summary: mention.excerpt.isEmpty ? String(boundedRawText.prefix(160)) : mention.excerpt,
            rawText: boundedRawText,
            sourceRecordID: recordID
        )

        if let idx = targetIndex {
            // Upgrade official name if we previously only knew a shorter nickname and now learned the full name
            let cleanOfficial = mention.officialName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanOfficial.isEmpty && cleanOfficial.count > people[idx].officialName.count && people[idx].matchesName(cleanOfficial) == false {
                people[idx].nicknames = mergeUniqueStrings(existing: people[idx].nicknames, incoming: [people[idx].officialName])
                people[idx].officialName = cleanOfficial
            }
            people[idx].nicknames = mergeUniqueStrings(existing: people[idx].nicknames, incoming: candidateNames)
                .filter { $0.caseInsensitiveCompare(people[idx].officialName) != .orderedSame }
            if !mention.relationship.isEmpty && people[idx].relationshipCategory == "Bekannte" {
                people[idx].relationshipCategory = mention.relationship
            }
            if let bday = mention.birthday?.trimmingCharacters(in: .whitespacesAndNewlines), !bday.isEmpty {
                people[idx].birthday = bday
            }
            people[idx].likesAndHighlights = mergeUniqueStrings(existing: people[idx].likesAndHighlights, incoming: mention.likes)
            people[idx].factsAndNotes = mergeUniqueStrings(existing: people[idx].factsAndNotes, incoming: mention.facts)
            people[idx].knownConnections = mergeUniqueStrings(existing: people[idx].knownConnections, incoming: mention.knows)
            people[idx].interactions.insert(interaction, at: 0)
            people[idx].lastMentionedAt = max(people[idx].lastMentionedAt, date)
        } else {
            let newOfficial = mention.officialName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? primaryName : mention.officialName
            let cleanNicknames = mention.nicknames
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.caseInsensitiveCompare(newOfficial) != .orderedSame }
            let card = PersonCard(
                officialName: newOfficial,
                nicknames: mergeUniqueStrings(existing: [], incoming: cleanNicknames),
                relationshipCategory: mention.relationship.isEmpty ? "Bekannte" : mention.relationship,
                birthday: mention.birthday?.trimmingCharacters(in: .whitespacesAndNewlines),
                likesAndHighlights: mergeUniqueStrings(existing: [], incoming: mention.likes),
                factsAndNotes: mergeUniqueStrings(existing: [], incoming: mention.facts),
                knownConnections: mergeUniqueStrings(existing: [], incoming: mention.knows),
                interactions: [interaction],
                lastMentionedAt: date
            )
            people.insert(card, at: 0)
        }

        people.sort { $0.lastMentionedAt > $1.lastMentionedAt }
        persistAll()
    }

    func createPersonCard(
        officialName: String,
        nicknames: [String],
        relationship: String,
        birthday: String?
    ) {
        let clean = officialName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let bday = birthday?.trimmingCharacters(in: .whitespacesAndNewlines)
        let card = PersonCard(
            officialName: clean,
            nicknames: nicknames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            relationshipCategory: relationship.isEmpty ? "Freundeskreis" : relationship,
            birthday: (bday?.isEmpty == false) ? bday : nil
        )
        people.insert(card, at: 0)
        persistAll()
    }

    func addDirectNoteToPerson(personID: UUID, text: String, sourceLabel: String = "Text / Nachricht") {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let idx = people.firstIndex(where: { $0.id == personID }) else { return }
        let entry = PersonInteractionEntry(
            date: Date(),
            source: sourceLabel,
            summary: String(clean.prefix(160)),
            rawText: clean
        )
        people[idx].interactions.insert(entry, at: 0)
        people[idx].lastMentionedAt = Date()
        people.sort { $0.lastMentionedAt > $1.lastMentionedAt }
        persistAll()
    }

    func updatePersonMetadata(
        personID: UUID,
        officialName: String,
        nicknamesCSV: String,
        relationship: String,
        birthday: String,
        likes: [String],
        facts: [String],
        connections: [String]
    ) {
        guard let idx = people.firstIndex(where: { $0.id == personID }) else { return }
        let cleanName = officialName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            people[idx].officialName = cleanName
        }
        people[idx].nicknames = nicknamesCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(people[idx].officialName) != .orderedSame }
        people[idx].relationshipCategory = relationship.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBday = birthday.trimmingCharacters(in: .whitespacesAndNewlines)
        people[idx].birthday = cleanBday.isEmpty ? nil : cleanBday
        people[idx].likesAndHighlights = likes
        people[idx].factsAndNotes = facts
        people[idx].knownConnections = connections
        persistAll()
    }

    func deletePerson(id: UUID) {
        people.removeAll { $0.id == id }
        persistAll()
    }

    // MARK: - Lecture & Meeting Sessions + 30-Day Monthly Condensation

    func addOrUpdateSession(_ session: StudyOrMeetingSession) {
        var copy = session
        copy.markdownFilePath = writeSessionMarkdown(copy)
        if let idx = sessions.firstIndex(where: { $0.sourceRecordID != nil && $0.sourceRecordID == copy.sourceRecordID }) {
            sessions[idx] = copy
        } else if let idx = sessions.firstIndex(where: { $0.id == copy.id }) {
            sessions[idx] = copy
        } else {
            sessions.insert(copy, at: 0)
        }
        sessions.sort { $0.createdAt > $1.createdAt }
        persistAll()
    }

    func markSessionAccessed(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].lastAccessedAt = Date()
        persistAll()
    }

    func sessionsEligibleForMonthlyCondensation(referenceDate: Date = Date()) -> [StudyOrMeetingSession] {
        guard let threshold = Calendar.current.date(byAdding: .day, value: -30, to: referenceDate) else {
            return []
        }
        return sessions.filter { !$0.isMonthlyCondensed && $0.lastAccessedAt < threshold }
    }

    func applyMonthlyCondensation(
        sessionID: UUID,
        condensedSummary: String,
        keyPoints: [String],
        actionItems: [String]
    ) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[idx].summary = condensedSummary
        sessions[idx].keyPoints = keyPoints
        sessions[idx].actionItems = actionItems
        sessions[idx].isMonthlyCondensed = true
        sessions[idx].condensedAt = Date()
        sessions[idx].markdownFilePath = writeSessionMarkdown(sessions[idx])
        persistAll()
    }

    func deleteSession(id: UUID) {
        sessions.removeAll { $0.id == id }
        persistAll()
    }

    // MARK: - Persistence & Markdown Export

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sessionsDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: peopleDirectoryURL, withIntermediateDirectories: true)
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: vocabularyJSONURL),
           let decoded = try? decoder.decode([PersonalVocabularyEntry].self, from: data) {
            vocabulary = decoded
        }
        if let data = try? Data(contentsOf: sessionsJSONURL),
           let decoded = try? decoder.decode([StudyOrMeetingSession].self, from: data) {
            sessions = decoded.sorted { $0.createdAt > $1.createdAt }
        }
        if let data = try? Data(contentsOf: peopleJSONURL),
           let decoded = try? decoder.decode([PersonCard].self, from: data) {
            people = decoded.sorted { $0.lastMentionedAt > $1.lastMentionedAt }
        }
    }

    private func persistAll() {
        ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        if let vData = try? encoder.encode(vocabulary) {
            try? vData.write(to: vocabularyJSONURL, options: .atomic)
        }
        if let sData = try? encoder.encode(sessions) {
            try? sData.write(to: sessionsJSONURL, options: .atomic)
        }
        if let pData = try? encoder.encode(people) {
            try? pData.write(to: peopleJSONURL, options: .atomic)
        }
        syncVocabularyMarkdown()
        syncPeopleMarkdownFiles()
    }

    private func syncVocabularyMarkdown() {
        var lines = ["# SpeakEasy Persönliches Wörterbuch & Jargon", ""]
        for entry in vocabulary {
            let aliasText = entry.aliases.isEmpty ? "" : " (auch gehört als: \(entry.aliases.joined(separator: ", ")))"
            let noteText = entry.notes.isEmpty ? "" : " — \(entry.notes)"
            lines.append("- **\(entry.term)** [\(entry.category) · \(entry.usageCount)×]\(aliasText)\(noteText)")
        }
        try? lines.joined(separator: "\n").write(to: vocabularyMarkdownURL, atomically: true, encoding: .utf8)
    }

    private func syncPeopleMarkdownFiles() {
        for person in people {
            let fileURL = peopleDirectoryURL.appendingPathComponent(safeFilename(person.officialName) + ".md")
            var lines = ["# \(person.displayTitle)", "- Kategorie: \(person.relationshipCategory)"]
            if let bday = person.birthday, !bday.isEmpty {
                lines.append("- Geburtstag: \(bday)")
            }
            if !person.likesAndHighlights.isEmpty {
                lines.append("")
                lines.append("## Was \(person.officialName) mag / geil fand")
                lines.append(contentsOf: person.likesAndHighlights.map { "- \($0)" })
            }
            if !person.factsAndNotes.isEmpty {
                lines.append("")
                lines.append("## Notizen & Fakten")
                lines.append(contentsOf: person.factsAndNotes.map { "- \($0)" })
            }
            if !person.knownConnections.isEmpty {
                lines.append("")
                lines.append("## Wer wen kennt")
                lines.append(contentsOf: person.knownConnections.map { "- \($0)" })
            }
            if !person.interactions.isEmpty {
                lines.append("")
                lines.append("## Verlauf & Gespeichertes")
                for item in person.interactions {
                    lines.append("- [\(item.date.formatted(date: .abbreviated, time: .shortened)) | \(item.source)] \(item.rawText)")
                }
            }
            try? lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private func writeSessionMarkdown(_ session: StudyOrMeetingSession) -> String {
        let dayKey = Self.dayKeyFormatter.string(from: session.createdAt)
        let url = sessionsDirectoryURL.appendingPathComponent("\(dayKey)_\(safeFilename(session.title)).md")
        var lines = [
            "# [\(session.kind.rawValue)] \(session.title)",
            "Datum: \(dayKey) · Zuletzt genutzt: \(Self.dayKeyFormatter.string(from: session.lastAccessedAt))",
            ""
        ]
        if session.isMonthlyCondensed {
            lines.append("> Automatisch zusammengefasst nach >1 Monat Inaktivität (Originaltext unten erhalten).")
            lines.append("")
        }
        lines.append("## Zusammenfassung")
        lines.append(session.summary)
        if !session.keyPoints.isEmpty {
            lines.append("")
            lines.append("## Wichtigste Punkte")
            lines.append(contentsOf: session.keyPoints.map { "- \($0)" })
        }
        if !session.actionItems.isEmpty {
            lines.append("")
            lines.append("## Nächste Schritte / Aufgaben")
            lines.append(contentsOf: session.actionItems.map { "- [ ] \($0)" })
        }
        lines.append("")
        lines.append("## Volltext (erhalten)")
        lines.append(session.rawTranscript)
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    private func mergeUniqueStrings(existing: [String], incoming: [String]) -> [String] {
        var result = existing
        var seen = Set(existing.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        for item in incoming {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if seen.insert(clean.lowercased()).inserted {
                result.append(clean)
            }
        }
        return result
    }

    private func safeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Eintrag" : cleaned
    }
}
