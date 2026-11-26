@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

enum SpeechProcessorError: LocalizedError {
    case permissionDenied
    case recognizerUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Spracherkennung nicht erlaubt. Bitte unter Einstellungen → Datenschutz → Spracherkennung aktivieren."
        case .recognizerUnavailable:
            return "Lokale Spracherkennung ist aktuell nicht verfügbar."
        }
    }
}

/// On-device Speech Transcription + Automatic Categorization (Labor / Vorlesung / Meeting)
/// extracting institute, instructions, materials, measurements & ready-to-AirDrop reports.
struct OnDeviceSpeechProcessor: Sendable {
    func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func transcribeQuickClip(audioURL: URL) async throws -> String {
        let granted = await requestSpeechPermission()
        guard granted else { throw SpeechProcessorError.permissionDenied }

        let utterances = try await recognizeSegments(in: audioURL, chunkOffsetSeconds: 0)
        return utterances.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func processLongSession(
        folderURL: URL,
        chunkRelativePaths: [String],
        bookmarks: [Double],
        macOllamaURL: String?,
        macModel: String = "gemma4:e2b"
    ) async throws -> (
        kind: iOSSessionKind,
        instituteOrContext: String,
        reportMarkdown: String,
        fullTranscript: String
    ) {
        let granted = await requestSpeechPermission()
        guard granted else { throw SpeechProcessorError.permissionDenied }

        var lines: [(timestamp: Double, text: String, isBookmark: Bool)] = []
        var offsetSeconds: Double = 0

        for relPath in chunkRelativePaths {
            let chunkURL = folderURL.appendingPathComponent(relPath)
            guard FileManager.default.fileExists(atPath: chunkURL.path) else { continue }

            let assetDuration = (try? AVAudioPlayer(contentsOf: chunkURL).duration) ?? 0
            let recognized = (try? await recognizeSegments(in: chunkURL, chunkOffsetSeconds: offsetSeconds)) ?? []

            for seg in recognized {
                let nearBookmark = bookmarks.contains { abs($0 - seg.globalStart) <= 8.0 }
                lines.append((seg.globalStart, seg.text, nearBookmark))
            }
            offsetSeconds += assetDuration
        }

        let fullTranscript = lines.map { item in
            let ts = LabSession.formatTimestamp(item.timestamp)
            let mark = item.isBookmark ? " ★" : ""
            return "[\(ts)]\(mark) \(item.text)"
        }.joined(separator: "\n")

        let detectedKind = detectSessionKind(in: fullTranscript)
        let institute = extractInstituteOrContext(in: fullTranscript)

        var reportMarkdown = ""
        if let macURL = macOllamaURL, !macURL.isEmpty,
           let gemmaReport = try? await generateReportViaMacOllama(
               transcript: fullTranscript,
               kind: detectedKind,
               baseURL: macURL,
               model: macModel
           ),
           !gemmaReport.isEmpty {
            reportMarkdown = gemmaReport
        } else {
            reportMarkdown = buildOnDeviceStructuredReport(
                kind: detectedKind,
                institute: institute,
                lines: lines,
                totalDuration: offsetSeconds
            )
        }

        return (detectedKind, institute, reportMarkdown, fullTranscript)
    }

    // MARK: - Segmented Speech Recognition

    private func recognizeSegments(
        in fileURL: URL,
        chunkOffsetSeconds: Double
    ) async throws -> [(globalStart: Double, globalEnd: Double, text: String)] {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE")), recognizer.isAvailable else {
            throw SpeechProcessorError.recognizerUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let result: SFSpeechRecognitionResult = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { res, err in
                if resumed { return }
                if let err {
                    resumed = true
                    continuation.resume(throwing: err)
                    return
                }
                if let res, res.isFinal {
                    resumed = true
                    continuation.resume(returning: res)
                }
            }
        }

        let wordSegments = result.bestTranscription.segments
        guard !wordSegments.isEmpty else {
            let plain = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? [] : [(chunkOffsetSeconds, chunkOffsetSeconds + 2, plain)]
        }

        var grouped: [(globalStart: Double, globalEnd: Double, text: String)] = []
        var curWords: [String] = []
        var curStart = wordSegments[0].timestamp
        var curEnd = wordSegments[0].timestamp + wordSegments[0].duration

        for seg in wordSegments {
            let gap = seg.timestamp - curEnd
            let span = (seg.timestamp + seg.duration) - curStart
            if !curWords.isEmpty && (gap > 0.9 || span > 20.0) {
                grouped.append((chunkOffsetSeconds + curStart, chunkOffsetSeconds + curEnd, curWords.joined(separator: " ")))
                curWords = []
                curStart = seg.timestamp
            }
            curWords.append(seg.substring)
            curEnd = seg.timestamp + seg.duration
        }

        if !curWords.isEmpty {
            grouped.append((chunkOffsetSeconds + curStart, chunkOffsetSeconds + curEnd, curWords.joined(separator: " ")))
        }
        return grouped
    }

    // MARK: - Lightweight Categorization (Labor / Vorlesung / Meeting)

    func detectSessionKind(in text: String) -> iOSSessionKind {
        let lower = text.lowercased()
        let labSignals = ["labor", "praktikum", "versuch", "institut", "pipett", "lösung", "probe", "reagenz", "protokoll", "versuchsaufbau", "betreuer", "titrat", "synthese"]
        let lectureSignals = ["vorlesung", "professor", "dozent", "klausur", "semester", "kapitel", "folie", "übung", "theorie"]
        let meetingSignals = ["meeting", "besprechung", "agenda", "sprint", "projekt", "deadline", "abstimmung"]

        let labScore = labSignals.filter { lower.contains($0) }.count
        let lectureScore = lectureSignals.filter { lower.contains($0) }.count
        let meetingScore = meetingSignals.filter { lower.contains($0) }.count

        if labScore >= lectureScore && labScore >= meetingScore && labScore > 0 { return .labor }
        if lectureScore >= meetingScore && lectureScore > 0 { return .vorlesung }
        if meetingScore > 0 { return .meeting }
        return .labor
    }

    private func extractInstituteOrContext(in text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        for line in lines.prefix(10) {
            let lower = line.lowercased()
            if lower.contains("institut") || lower.contains("praktikum") || lower.contains("vorlesung") || lower.contains("modul") || lower.contains("meeting") {
                return line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private func buildOnDeviceStructuredReport(
        kind: iOSSessionKind,
        institute: String,
        lines: [(timestamp: Double, text: String, isBookmark: Bool)],
        totalDuration: Double
    ) -> String {
        let bookmarked = lines.filter(\.isBookmark).map {
            "- [\(LabSession.formatTimestamp($0.timestamp))] ★ \($0.text)"
        }
        let instructions = lines.filter { item in
            let l = item.text.lowercased()
            return l.contains("anweis") || l.contains("soll") || l.contains("wichtig") || l.contains("achten") || l.contains("aufgabe") || l.contains("müssen")
        }.prefix(15).map {
            "- [\(LabSession.formatTimestamp($0.timestamp))] \($0.text)"
        }
        let measurements = lines.filter { item in
            item.text.lowercased().range(of: #"\d+\s?(ml|g|mg|kg|mol|°c|grad|min|sek|uhr|%|ph)"#, options: .regularExpression) != nil
        }.prefix(25).map {
            "- [\(LabSession.formatTimestamp($0.timestamp))] \($0.text)"
        }

        var parts = [
            "# [\(kind.rawValue)] Bericht",
            "- Gesamtdauer: \(LabSession.formatTimestamp(totalDuration))",
            "- Erkannte Abschnitte: \(lines.count)"
        ]
        if !institute.isEmpty {
            parts.append("- Institut / Kontext: \(institute)")
        }
        parts.append("")

        if !bookmarked.isEmpty {
            parts.append("## Markierte Lesezeichen (★)")
            parts.append(contentsOf: bookmarked)
            parts.append("")
        }
        if !instructions.isEmpty {
            parts.append("## Anweisungen & Wichtige Hinweise")
            parts.append(contentsOf: instructions)
            parts.append("")
        }
        if !measurements.isEmpty {
            parts.append("## Erkannte Messwerte & Zeiten")
            parts.append(contentsOf: measurements)
            parts.append("")
        }

        parts.append("## Tipp für deinen Mac")
        parts.append("Oben auf **AirDrop → MacBook** tippen und die Datei einfach auf das kleine orange SpeakEasy-Feld ziehen – dein Mac übernimmt automatisch Feinauswertung & Kategorisierung.")
        return parts.joined(separator: "\n")
    }

    private func generateReportViaMacOllama(transcript: String, kind: iOSSessionKind, baseURL: String, model: String) async throws -> String {
        var norm = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while norm.hasSuffix("/") { norm.removeLast() }
        guard let url = URL(string: norm + "/v1/chat/completions") else { return "" }

        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.15,
            "reasoning_effort": "none",
            "messages": [
                ["role": "system", "content": "Erstelle ein strukturiertes \(kind.rawValue)-Protokoll auf Deutsch (Markdown) inkl. Institut/Kontext, Beteiligten, Anweisungen, Materialien/Messwerten und Zusammenfassung."],
                ["role": "user", "content": String(transcript.prefix(40_000))]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return "" }

        struct Resp: Decodable {
            struct Choice: Decodable {
                struct Msg: Decodable { let content: String? }
                let message: Msg
            }
            let choices: [Choice]
        }
        return (try JSONDecoder().decode(Resp.self, from: data)).choices.first?.message.content ?? ""
    }
}
