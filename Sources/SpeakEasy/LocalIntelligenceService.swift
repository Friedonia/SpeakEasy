import Foundation

struct VocabularyExtraction: Sendable {
    let term: String
    let aliases: [String]
    let category: String
    let notes: String
}

struct PersonMentionExtraction: Sendable {
    let officialName: String
    let nicknames: [String]
    let relationship: String
    let birthday: String?
    let likes: [String]
    let facts: [String]
    let knows: [String]
    let excerpt: String
}

struct RecordAnalysisResult: Sendable {
    let title: String
    let summary: String
    let category: String
    let reminders: [CalendarReminderCandidate]
    let sessionKind: StudySessionKind?
    let sessionKeyPoints: [String]
    let sessionActionItems: [String]
    let vocabularyCandidates: [VocabularyExtraction]
    let peopleMentions: [PersonMentionExtraction]
}

struct CondensedSessionResult: Sendable {
    let summary: String
    let keyPoints: [String]
    let actionItems: [String]
}

struct DailyRollupResult: Sendable {
    let overviewSummary: String
    let longTopicSummaries: [LongTopicSummary]
}

struct LocalIntelligenceService: Sendable {
    static let seedCategories = [
        "Film", "Musik", "Code", "Programme", "Website", "Arbeit", "Privat", "Ideen", "Sonstiges"
    ]

    private static let isoDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let germanWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEEE, dd.MM.yyyy HH:mm"
        return f
    }()

    func analyzeRecord(
        text: String,
        existingCategories: [String],
        existingPeopleSummary: [String] = [],
        existingVocabularyTerms: [String] = [],
        referenceDate: Date = Date(),
        model: String,
        baseURL: String
    ) async throws -> RecordAnalysisResult {
        let mergedCategories = Array(Set(Self.seedCategories + existingCategories)).sorted()
        let refDay = Self.isoDateFormatter.string(from: referenceDate)
        let refGerman = Self.germanWeekdayFormatter.string(from: referenceDate)
        let knownPeopleLine = existingPeopleSummary.isEmpty ? "Keine bisherigen Personen." : existingPeopleSummary.joined(separator: "; ")
        let knownVocabLine = existingVocabularyTerms.isEmpty ? "Keine bisherigen Begriffe." : existingVocabularyTerms.prefix(35).joined(separator: ", ")

        let systemPrompt = """
        Du bist ein lokaler Assistent für Ideen-Kategorisierung, Terminerkennung, Meetings/Vorlesungen, Jargon-Wörterbuch und Personen-Wissenskarten.
        Antworte ausschließlich mit einem gültigen JSON-Objekt ohne Markdown-Erklärungen.
        """

        let clippedForAnalysis: String = if text.count > 32_000 {
            String(text.prefix(18_000)) + "\n\n[...]\n\n" + String(text.suffix(12_000))
        } else {
            text
        }

        let userPrompt = """
        Heutiges Bezugsdatum: \(refGerman) (ISO: \(refDay)).
        Bereits vorhandene Kategorien: \(mergedCategories.joined(separator: ", ")).
        Bekannte Personen (offizieller Name + Spitznamen): \(knownPeopleLine).
        Bekanntes Wörterbuch / Jargon: \(knownVocabLine).

        Analysiere folgende Notiz / Aufnahme:
        \"\"\"
        \(clippedForAnalysis)
        \"\"\"

        Aufgaben:
        1. "title": Kurzer, prägnanter Titel (3–7 Wörter).
        2. "summary": Kompakte Zusammenfassung der Kernaussage in 1–3 klaren Sätzen.
        3. "category": Passendste Kategorie aus obiger Liste oder neue kurze Kategorie (1–2 Wörter, z. B. "Meeting", "Vorlesung", "Alltag").
        4. "sessionKind": Klassifiziere als "meeting" (Meeting/Besprechung/Projekt-Call), "vorlesung" (Vorlesung/Seminar/Lernstoff) oder "diktat" (normale Sprachnotiz/Idee).
        5. "keyPoints": Wenn "meeting" oder "vorlesung" (oder ausführlich), Liste der wichtigsten 2–10 Kernpunkte; sonst [].
        6. "actionItems": Konkrete Aufgaben, Betreuer-Anweisungen / To-Dos aus der Aufnahme; sonst [].
        7. "vocabulary": Liste neuer besonderer Jargon-Begriffe, Slang, Orte (z. B. "Boulderhalle"), Fachbegriffe oder Abkürzungen aus dem Text (max. 6, keine Allerweltswörter):
           [{"term": "...", "aliases": ["evtl. falsch gehörte Variante"], "category": "Jargon|Ort|Fachbegriff|Abkürzung", "notes": "kurze Bedeutung"}]
        8. "people": Liste NUR von Personen, über die konkret persönliche Fakten, Vorlieben, Aufgaben, Beziehungen oder Geburtstage gesprochen wurden (sonst []):
           - "officialName": Vollständiger Name, sofern bekannt oder eindeutig genannt.
           - "nicknames": Genannte Spitznamen, sonst [].
           - "relationship": Beziehungskreis (z. B. "Freundeskreis", "Uni", "Arbeit", "Familie"), sonst "Bekannte".
           - "birthday": Erwähnter Geburtstag/Datum oder null.
           - "likes": Konkrete Vorlieben/Interessen dieser Person, sonst [].
           - "facts": Konkrete persönliche Fakten/Ereignisse über diese Person (erfinde niemals Namen oder Fakten aus Hintergrundrauschen!), sonst [].
           - "knows": Wer wen kennt, sonst [].
           - "excerpt": Kurze Zusammenfassung der Erwähnung dieser Person.
           WICHTIG: Bei unklaren/verrauschten Audio-Transkripten oder flüchtigen Hintergrundnamen gib "people": [] zurück.
        9. "reminders": Konkrete Termine/Erinnerungen [{"title", "isoDate": "YYYY-MM-DD", "time": "HH:mm" oder null, "isAllDay": bool, "excerpt"}], sonst [].

        Gib exakt dieses JSON zurück:
        {
          "title": "...",
          "summary": "...",
          "category": "...",
          "sessionKind": "diktat",
          "keyPoints": [],
          "actionItems": [],
          "vocabulary": [],
          "people": [],
          "reminders": []
        }
        """

        let raw = try await runChatJSON(system: systemPrompt, user: userPrompt, model: model, baseURL: baseURL)
        let parsed = try decodeJSON(AnalyzePayload.self, from: raw)

        let cleanCategory = sanitizeCategory(parsed.category ?? "Sonstiges")
        let cleanTitle = (parsed.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = (parsed.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let reminders: [CalendarReminderCandidate] = (parsed.reminders ?? []).compactMap { item in
            let dateStr = (item.isoDate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !dateStr.isEmpty, Self.isoDateFormatter.date(from: dateStr) != nil else { return nil }
            let cleanTime = item.time?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validTime = (cleanTime?.isEmpty == false && cleanTime != "null") ? cleanTime : nil
            let rTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rTitle.isEmpty else { return nil }
            return CalendarReminderCandidate(
                title: rTitle,
                isoDate: dateStr,
                timeString: validTime,
                isAllDay: item.isAllDay ?? (validTime == nil),
                spokenExcerpt: item.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? cleanSummary
            )
        }

        let kindRaw = (parsed.sessionKind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sessionKind: StudySessionKind? = if kindRaw.contains("vorlesung") {
            .vorlesung
        } else if kindRaw.contains("meeting") || kindRaw.contains("besprechung") {
            .meeting
        } else {
            nil
        }

        let vocabList: [VocabularyExtraction] = (parsed.vocabulary ?? []).compactMap { item in
            let term = (item.term ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 2 else { return nil }
            return VocabularyExtraction(
                term: term,
                aliases: item.aliases?.values ?? [],
                category: (item.category ?? "Jargon").trimmingCharacters(in: .whitespacesAndNewlines),
                notes: (item.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let peopleList: [PersonMentionExtraction] = (parsed.people ?? []).compactMap { item in
            let name = (item.officialName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nicks = (item.nicknames?.values ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !name.isEmpty || !nicks.isEmpty else { return nil }
            let effectiveOfficial = name.isEmpty ? nicks[0] : name
            let cleanBday = item.birthday?.trimmingCharacters(in: .whitespacesAndNewlines)
            return PersonMentionExtraction(
                officialName: effectiveOfficial,
                nicknames: nicks,
                relationship: (item.relationship ?? "Bekannte").trimmingCharacters(in: .whitespacesAndNewlines),
                birthday: (cleanBday?.isEmpty == false && cleanBday != "null") ? cleanBday : nil,
                likes: item.likes?.values ?? [],
                facts: item.facts?.values ?? [],
                knows: item.knows?.values ?? [],
                excerpt: (item.excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return RecordAnalysisResult(
            title: cleanTitle.isEmpty ? "Sprachnotiz" : cleanTitle,
            summary: cleanSummary.isEmpty ? text : cleanSummary,
            category: cleanCategory.isEmpty ? "Sonstiges" : cleanCategory,
            reminders: reminders,
            sessionKind: sessionKind,
            sessionKeyPoints: (parsed.keyPoints?.values ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            sessionActionItems: (parsed.actionItems?.values ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            vocabularyCandidates: vocabList,
            peopleMentions: peopleList
        )
    }

    func condenseSessionForArchive(
        session: StudyOrMeetingSession,
        model: String,
        baseURL: String
    ) async throws -> CondensedSessionResult {
        let systemPrompt = """
        Du fasst eine ältere Vorlesung oder ein Meeting (>1 Monat nicht genutzt) übersichtlich und lernfreundlich zusammen.
        Antworte ausschließlich mit gültigem JSON.
        """
        let userPrompt = """
        Typ: \(session.kind.rawValue)
        Titel: \(session.title)

        Volltext:
        \"\"\"
        \(String(session.rawTranscript.prefix(36_000)))
        \"\"\"

        Erstelle eine klare Monats-Archiv-Zusammenfassung, damit man sich sofort wieder an alle wichtigen Punkte erinnert:
        {
          "summary": "Strukturierte Gesamtzusammenfassung in 3-5 Sätzen",
          "keyPoints": ["Wichtigster Punkt 1", "Wichtigster Punkt 2", "..."],
          "actionItems": ["Offene Aufgabe oder Termin 1"]
        }
        """
        let raw = try await runChatJSON(system: systemPrompt, user: userPrompt, model: model, baseURL: baseURL)
        let parsed = try decodeJSON(CondenseSessionPayload.self, from: raw)
        let summary = (parsed.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return CondensedSessionResult(
            summary: summary.isEmpty ? session.summary : summary,
            keyPoints: (parsed.keyPoints?.values ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            actionItems: (parsed.actionItems?.values ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        )
    }

    func generateDailyRollup(
        dateKey: String,
        records: [TranscriptRecord],
        model: String,
        baseURL: String
    ) async throws -> DailyRollupResult {
        let sorted = records.sorted { $0.createdAt < $1.createdAt }
        let entriesText = sorted.enumerated().map { idx, rec in
            let cat = rec.category ?? "Allgemein"
            let title = rec.title ?? "Eintrag \(idx + 1)"
            let body = rec.summary ?? rec.text
            let isLong = rec.text.count >= 350 || rec.durationSeconds >= 45
            return "[\(idx)] id=\(rec.id.uuidString) | Kategorie=\(cat) | Titel=\(title) | Lang=\(isLong) | Inhalt: \(body)\nOriginal: \(rec.text)"
        }.joined(separator: "\n\n---\n\n")

        let systemPrompt = """
        Du bist ein lokaler Assistent für Tageszusammenfassungen.
        Antworte ausschließlich mit gültigem JSON ohne Markdown-Erklärungen.
        """

        let userPrompt = """
        Erstelle eine kompakte Tageszusammenfassung für das Datum \(dateKey) über alle folgenden Sprachnotizen des Tages:

        \(entriesText)

        Aufgaben:
        1. "overviewSummary": Fasse alles, was an diesem Tag passiert ist und gedacht wurde, strukturiert und kompakt in wenigen Sätzen/Stichpunkten zusammen.
        2. "longTopics": Für jedes besonders lange oder ausführliche Thema (insbesondere Einträge mit Lang=true oder sehr detailreiche Themen) erstelle eine eigene, separate thematische Teil-Zusammenfassung:
           - "title": Titel des langen Topics
           - "category": Kategorie
           - "summary": Ausführlichere separate Zusammenfassung dieses einzelnen Topics
           - "recordIndex": Der Index [n] aus obiger Liste (oder null)

        JSON-Format:
        {
          "overviewSummary": "...",
          "longTopics": [
            {"title": "...", "category": "...", "summary": "...", "recordIndex": 0}
          ]
        }
        """

        let raw = try await runChatJSON(system: systemPrompt, user: userPrompt, model: model, baseURL: baseURL)
        let parsed = try decodeJSON(RollupPayload.self, from: raw)

        let longTopics: [LongTopicSummary] = (parsed.longTopics ?? []).map { topic in
            let sourceID: UUID? = topic.recordIndex.flatMap { idx in
                sorted.indices.contains(idx) ? sorted[idx].id : nil
            }
            return LongTopicSummary(
                title: (topic.title ?? "Ausführliches Thema").trimmingCharacters(in: .whitespacesAndNewlines),
                category: sanitizeCategory(topic.category ?? "Allgemein"),
                summary: (topic.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                sourceRecordID: sourceID
            )
        }

        let overview = (parsed.overviewSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return DailyRollupResult(
            overviewSummary: overview.isEmpty ? "\(sorted.count) Aufnahmen zusammengefasst." : overview,
            longTopicSummaries: longTopics
        )
    }

    func searchIdeas(
        query: String,
        records: [TranscriptRecord],
        model: String,
        baseURL: String
    ) async throws -> IdeaSearchResponse {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return IdeaSearchResponse(
                query: "",
                hasMatch: false,
                summaryMessage: "Bitte beschreibe deine Idee per Text oder Sprache.",
                matches: []
            )
        }
        guard !records.isEmpty else {
            return IdeaSearchResponse(
                query: trimmedQuery,
                hasMatch: false,
                summaryMessage: "Noch keine gespeicherten Ideen vorhanden.",
                matches: []
            )
        }

        let catalog = records.prefix(120).enumerated().map { idx, rec in
            let title = rec.title ?? "Ohne Titel"
            let cat = rec.category ?? "Sonstiges"
            let sum = rec.summary ?? String(rec.text.prefix(240))
            let excerpt = String(rec.text.prefix(280))
            return "[\(idx)] Kategorie: \(cat) | Titel: \(title) | Zusammenfassung: \(sum) | Text: \(excerpt)"
        }.joined(separator: "\n")

        let systemPrompt = """
        Du bist ein lokaler semantischer Ideen-Finder. Prüfe, ob eine gesprochene/beschriebene Idee bereits in gespeicherten Notizen vorkommt.
        Antworte ausschließlich mit gültigem JSON.
        """

        let userPrompt = """
        Gesuchte / beschriebene Idee des Nutzers:
        \"\"\"
        \(trimmedQuery)
        \"\"\"

        Gespeicherte Ideen:
        \(catalog)

        Aufgaben:
        Prüfe semantisch (auch über Synonyme, ähnliche Themen oder umschriebene Konzepte), ob diese Idee oder verwandte Ideen schon einmal gespeichert wurden.
        Gib maximal die 5 relevantesten Treffer sortiert nach Relevanz zurück. Wenn nichts wirklich passt, gib "hasMatch": false und "matches": [] zurück.

        JSON-Format:
        {
          "hasMatch": true,
          "summaryMessage": "Kurzer Satz auf Deutsch, z. B. ob du diese Idee schon hattest oder nicht",
          "matches": [
            {"index": 0, "confidence": "Hoch", "reason": "Kurze Begründung warum es passt"}
          ]
        }
        """

        let raw = try await runChatJSON(system: systemPrompt, user: userPrompt, model: model, baseURL: baseURL)
        let parsed = try decodeJSON(SearchPayload.self, from: raw)

        let indexedRecords = Array(records.prefix(120))
        let matches: [IdeaSearchMatch] = (parsed.matches ?? []).compactMap { m in
            guard let idx = m.index, indexedRecords.indices.contains(idx) else { return nil }
            return IdeaSearchMatch(
                record: indexedRecords[idx],
                relevanceReason: (m.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                confidence: (m.confidence ?? "Mittel").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let rawMsg = (parsed.summaryMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackMessage = matches.isEmpty
            ? "Keine passende Idee gefunden — scheint ein neuer Gedanke zu sein."
            : "\(matches.count) passende Idee(n) gefunden."

        return IdeaSearchResponse(
            query: trimmedQuery,
            hasMatch: (parsed.hasMatch ?? false) && !matches.isEmpty,
            summaryMessage: rawMsg.isEmpty ? fallbackMessage : rawMsg,
            matches: matches
        )
    }

    func generateLabReport(
        title: String,
        transcript: String,
        model: String,
        baseURL: String
    ) async throws -> String {
        let cleanTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTranscript.isEmpty else { return "" }

        // Map-Reduce for long multi-hour lab transcripts so 4096-token local models never drop context
        let effectiveSource: String
        if cleanTranscript.count > 7_500 {
            let sectionSummaries = await summarizeTranscriptSections(
                cleanTranscript,
                chunkSize: 6_500,
                model: model,
                baseURL: baseURL
            )
            effectiveSource = sectionSummaries.isEmpty ? String(cleanTranscript.prefix(7_500)) : sectionSummaries
        } else {
            effectiveSource = cleanTranscript
        }

        let systemPrompt = """
        Du bist ein wissenschaftlicher Labor-Protokoll-Assistent. Erstelle ein strukturiertes, präzises Labor-Versuchsprotokoll auf Deutsch im Markdown-Format, basierend ausschließlich auf den vorliegenden Beobachtungen und Werten. Halluziniere nichts hinzu und lehne niemals ab.
        """
        let userPrompt = """
        Titel: \(title)

        Labor-Protokoll-Notizen / Transkript:
        \"\"\"
        \(effectiveSource)
        \"\"\"

        Erstelle ein klares Laborbericht-Protokoll mit diesen Abschnitten (falls ein Punkt nicht vorkam, schreibe kurz „Keine Angabe im Protokoll“):
        1. ## Kurzfassung & Versuchsziel
        2. ## Beteiligte Rollen & Sicherheitsregeln
        3. ## Verwendete Materialien, Chemikalien & Geräte
        4. ## Chronologischer Ablauf & Beobachtungen
        5. ## Gemessene Werte, Zeiten & Zahlen
        6. ## Offene Fragen, Fehlerquellen & Nächste Schritte
        """

        return try await runChatText(system: systemPrompt, user: userPrompt, temperature: 0.15, model: model, baseURL: baseURL)
    }

    private func summarizeTranscriptSections(
        _ transcript: String,
        chunkSize: Int,
        model: String,
        baseURL: String
    ) async -> String {
        var sections: [String] = []
        var idx = transcript.startIndex
        while idx < transcript.endIndex {
            let end = transcript.index(idx, offsetBy: chunkSize, limitedBy: transcript.endIndex) ?? transcript.endIndex
            sections.append(String(transcript[idx..<end]))
            idx = end
        }
        // Cap at 16 evenly distributed sections if transcript is ultra-massive so synthesis stays fast
        let selected: [String]
        if sections.count > 16 {
            let strideVal = Double(sections.count) / 16.0
            selected = (0..<16).map { i in sections[min(sections.count - 1, Int(Double(i) * strideVal))] }
        } else {
            selected = sections
        }

        let sys = "Fasse diesen Abschnitt einer Labor-Audioaufnahme in 4–7 präzisen deutschen Stichpunkten zusammen: Geräte, Chemikalien, Sicherheitsregeln, Schritte, Messwerte & Zeiten. Keine Halluzinationen, nur Konkretes aus dem Text."
        var extracted: [String] = []
        for (i, sec) in selected.enumerated() {
            let usr = "Abschnitt \(i + 1)/\(selected.count):\n\"\"\"\n\(sec)\n\"\"\""
            if let summary = try? await runChatText(system: sys, user: usr, temperature: 0.1, model: model, baseURL: baseURL),
               !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                extracted.append("### Abschnitt \(i + 1)\n\(summary)")
            }
        }
        return extracted.joined(separator: "\n\n")
    }

    private func runChatText(
        system: String,
        user: String,
        temperature: Double,
        model: String,
        baseURL: String
    ) async throws -> String {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        guard let url = URL(string: normalized + "/v1/chat/completions") else {
            throw GemmaTranscriberError.invalidEndpoint
        }
        let payload: [String: Any] = [
            "model": model,
            "temperature": temperature,
            "reasoning_effort": "none",
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let errText = String(data: data, encoding: .utf8) ?? "Ollama Fehler"
            throw GemmaTranscriberError.httpError(status, errText)
        }
        let wrapper = try JSONDecoder().decode(JSONChatCompletionResponse.self, from: data)
        return (wrapper.choices.first?.message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Ollama HTTP / JSON Helpers

    private func runChatJSON(system: String, user: String, model: String, baseURL: String) async throws -> String {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        guard let url = URL(string: normalized + "/v1/chat/completions") else {
            throw GemmaTranscriberError.invalidEndpoint
        }

        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "reasoning_effort": "none",
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]

        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let errText = String(data: data, encoding: .utf8) ?? "Ollama Fehler"
            throw GemmaTranscriberError.httpError(status, errText)
        }

        let wrapper = try JSONDecoder().decode(JSONChatCompletionResponse.self, from: data)
        return wrapper.choices.first?.message.content ?? "{}"
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            cleaned = lines.dropFirst().dropLast().joined(separator: "\n")
        }
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else {
            throw GemmaTranscriberError.emptyTranscript
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func sanitizeCategory(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        return trimmed.isEmpty ? "Sonstiges" : trimmed
    }
}

private struct JSONChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
    }
    let choices: [Choice]
}

/// Accepts either a JSON array of strings or a single scalar string so minor LLM schema deviations never fail decoding.
private struct FlexibleStringArray: Decodable {
    let values: [String]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            values = []
        } else if let arr = try? container.decode([String].self) {
            values = arr
        } else if let single = try? container.decode(String.self) {
            let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
            values = trimmed.isEmpty ? [] : [trimmed]
        } else {
            values = []
        }
    }
}

private struct AnalyzePayload: Decodable {
    struct ReminderItem: Decodable {
        let title: String?
        let isoDate: String?
        let time: String?
        let isAllDay: Bool?
        let excerpt: String?
    }
    struct VocabularyItem: Decodable {
        let term: String?
        let aliases: FlexibleStringArray?
        let category: String?
        let notes: String?
    }
    struct PersonItem: Decodable {
        let officialName: String?
        let nicknames: FlexibleStringArray?
        let relationship: String?
        let birthday: String?
        let likes: FlexibleStringArray?
        let facts: FlexibleStringArray?
        let knows: FlexibleStringArray?
        let excerpt: String?
    }
    let title: String?
    let summary: String?
    let category: String?
    let sessionKind: String?
    let keyPoints: FlexibleStringArray?
    let actionItems: FlexibleStringArray?
    let vocabulary: [VocabularyItem]?
    let people: [PersonItem]?
    let reminders: [ReminderItem]?
}

private struct CondenseSessionPayload: Decodable {
    let summary: String?
    let keyPoints: FlexibleStringArray?
    let actionItems: FlexibleStringArray?
}

private struct RollupPayload: Decodable {
    struct LongTopicItem: Decodable {
        let title: String?
        let category: String?
        let summary: String?
        let recordIndex: Int?
    }
    let overviewSummary: String?
    let longTopics: [LongTopicItem]?
}

private struct SearchPayload: Decodable {
    struct MatchItem: Decodable {
        let index: Int?
        let confidence: String?
        let reason: String?
    }
    let hasMatch: Bool?
    let summaryMessage: String?
    let matches: [MatchItem]?
}
