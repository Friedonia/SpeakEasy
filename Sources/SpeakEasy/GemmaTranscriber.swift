import AppKit
import Foundation

enum GemmaTranscriberError: LocalizedError {
    case ollamaNotReachable(String)
    case invalidEndpoint
    case httpError(Int, String)
    case emptyTranscript

    var errorDescription: String? {
        switch self {
        case .ollamaNotReachable(let url):
            return "Ollama ist unter \(url) nicht erreichbar. Bitte starte Ollama."
        case .invalidEndpoint:
            return "Ungültige Ollama-URL."
        case .httpError(let code, let detail):
            return "Ollama Fehler (\(code)): \(detail)"
        case .emptyTranscript:
            return "Es wurde kein gesprochener Text erkannt."
        }
    }
}

struct GemmaTranscriber: Sendable {
    private static let transcriptionPrompt = """
    Clean dictation in the language spoken with proper punctuation and capitalization. Omit all filler sounds and hesitation words (such as äh, ähm, öh, öhm, hm, hmm, mhm, ah, uh, um, and verbal tic openers like "ja, okay") and false starts, while preserving the exact wording, meaning, and facts. Write numbers as continuous digits without internal spaces (e.g. 1522 instead of 1000 522 or 1 522, 15220 instead of 15 220). If the audio contains only silence, breathing, or background noise with no intelligible speech, output an empty string. Output only the cleaned text, no commentary.
    """

    func isServerReachable(baseURL: String) async -> Bool {
        guard let url = URL(string: normalizedBaseURL(baseURL) + "/api/version") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func ensureOllamaRunning(baseURL: String, autoStart: Bool) async -> Bool {
        if await isServerReachable(baseURL: baseURL) {
            return true
        }
        guard autoStart else { return false }

        let appURL = URL(fileURLWithPath: "/Applications/Ollama.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            await MainActor.run {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.hides = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }
        }

        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(400))
            if await isServerReachable(baseURL: baseURL) {
                return true
            }
        }
        return false
    }

    /// Immediately releases loaded Gemma weights from Ollama RAM/GPU so idle memory drops to zero.
    func unloadModel(model: String, baseURL: String) async {
        guard await isServerReachable(baseURL: baseURL),
              let url = URL(string: normalizedBaseURL(baseURL) + "/api/generate") else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 3.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["model": model, "keep_alive": 0]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: request)
    }

    func fetchAvailableModels(baseURL: String) async -> [String] {
        guard let url = URL(string: normalizedBaseURL(baseURL) + "/api/tags") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
            let names = decoded.models.map(\.name)
            // Prioritize Gemma 4 audio-capable edge models first
            let preferred = names.filter { $0.localizedCaseInsensitiveContains("gemma4") }
            let others = names.filter { !$0.localizedCaseInsensitiveContains("gemma4") }
            return preferred + others
        } catch {
            return []
        }
    }

    func transcribe(
        wavChunks: [Data],
        model: String,
        baseURL: String,
        autoStartOllama: Bool,
        vocabularyTerms: [String] = [],
        aliasMap: [(alias: String, canonical: String)] = []
    ) async throws -> String {
        let ready = await ensureOllamaRunning(baseURL: baseURL, autoStart: autoStartOllama)
        guard ready else {
            throw GemmaTranscriberError.ollamaNotReachable(baseURL)
        }

        let promptWithJargon = Self.buildTranscriptionPrompt(vocabularyTerms: vocabularyTerms)
        var parts: [String] = []
        for chunk in wavChunks {
            let text = try await transcribeSingleChunk(
                wavData: chunk,
                prompt: promptWithJargon,
                model: model,
                baseURL: baseURL
            )
            let cleaned = cleanTranscript(text)
            if !cleaned.isEmpty {
                parts.append(cleaned)
            }
        }

        let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutFillers = Self.cleanFillerWords(joined)
        let withAliases = Self.applyVocabularyAliases(withoutFillers, aliasMap: aliasMap)
        let normalized = Self.normalizeSpacedNumbers(withAliases)
        guard !normalized.isEmpty else {
            throw GemmaTranscriberError.emptyTranscript
        }
        return normalized
    }

    nonisolated static func buildTranscriptionPrompt(vocabularyTerms: [String]) -> String {
        let cleanTerms = vocabularyTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(20)
        guard !cleanTerms.isEmpty else {
            return transcriptionPrompt
        }
        return transcriptionPrompt + "\n[Spelling reference ONLY if heard in audio: \(cleanTerms.joined(separator: ", ")). Never output or repeat this reference list.]"
    }

    nonisolated static func applyVocabularyAliases(
        _ input: String,
        aliasMap: [(alias: String, canonical: String)]
    ) -> String {
        var text = input
        for pair in aliasMap where !pair.alias.isEmpty && !pair.canonical.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: pair.alias)
            if let regex = try? NSRegularExpression(pattern: "(?i)(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])") {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: NSRegularExpression.escapedTemplate(for: pair.canonical)
                )
            }
        }
        return text
    }

    /// Strips hesitation interjections (äh, ähm, hm, öhm, ah, ja okay ticks) while preserving valid German/English words and units.
    nonisolated static func cleanFillerWords(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 1. Strip bracketed hesitation interjections ", äh," or ", hm," cleanly without leaving stray commas
        let fillerAlternation = #"(?:[äa]h+m+|ä+h+|ö+h+m*|h+m+|m+h+m*|uh+m*|u+m{2,}|eh+m+|aah+|ahh+)"#
        if let bracketedRegex = try? NSRegularExpression(
            pattern: "(?i),\\s*\(fillerAlternation)(?:\\s*,)+"
        ) {
            text = bracketedRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: " "
            )
        }

        // 2. Strip standalone fillers at word boundaries (protecting units like "10 Ah" or real words like "um", "eher", "ähnlich")
        if let standaloneRegex = try? NSRegularExpression(
            pattern: "(?i)(?<![\\p{L}\\p{N}])\(fillerAlternation)(?![\\p{L}\\p{N}])"
        ) {
            text = standaloneRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: " "
            )
        }

        // 3. Strip standalone "ah" unless preceded by digits (e.g. "10 Ah")
        if let ahRegex = try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}])(?:ah+|Ah+(?=\s*[,;!?]))(?![\p{L}\p{N}])"#
        ) {
            let matches = ahRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                if let range = Range(match.range, in: text) {
                    let prefix = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                    if prefix.last?.isNumber != true {
                        text.replaceSubrange(range, with: " ")
                    }
                }
            }
        }

        func tidyPunctuation(_ raw: String) -> String {
            var s = raw.replacingOccurrences(of: #"\s*,\s*(?:,\s*)+"#, with: ", ", options: .regularExpression)
            s = s.replacingOccurrences(of: #",\s*([.!?])"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\s+([,.!?;:])"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"^\s*[,;:\-–—]+\s*"#, with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 4. Clean punctuation before checking discourse-tic openers like "Ja, okay," revealed after filler removal
        text = tidyPunctuation(text)

        // 5. Strip verbal-tic "ja, okay" at sentence starts or between commas
        if let openerRegex = try? NSRegularExpression(
            pattern: #"(?i)(?:^|(?<=[.!?]\s))ja,?\s+okay(?:[\s,;:.–-]+|$)"#
        ) {
            text = openerRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
        }
        if let midJaOkayRegex = try? NSRegularExpression(
            pattern: #"(?i),\s*ja,?\s+okay(?=\s*[,;.!?]|\s|$)"#
        ) {
            text = midJaOkayRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
        }

        // 6. Final punctuation & spacing cleanup
        text = tidyPunctuation(text)

        // Ensure first alphabetical character starts uppercase after stripping a leading capitalized filler
        if let firstLetter = text.firstIndex(where: \.isLetter) {
            let upper = String(text[firstLetter]).uppercased()
            text.replaceSubrange(firstLetter...firstLetter, with: upper)
        }
        return text
    }

    nonisolated static func normalizeSpacedNumbers(_ input: String) -> String {
        var text = input

        // 1. Join thousands-grouped numbers like "1 522", "15 220", "1 000 000", "100 000"
        if let groupRegex = try? NSRegularExpression(pattern: #"\b([1-9]\d{0,1}(?: \d{3})+)\b"#) {
            let matches = groupRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                if let range = Range(match.range, in: text) {
                    let compact = text[range].replacingOccurrences(of: " ", with: "")
                    text.replaceSubrange(range, with: compact)
                }
            }
        }
        if let hundredThousandRegex = try? NSRegularExpression(pattern: #"\b([1-9]\d{2}) (000(?: \d{3})*)\b"#) {
            let matches = hundredThousandRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                if let range = Range(match.range, in: text) {
                    let compact = text[range].replacingOccurrences(of: " ", with: "")
                    text.replaceSubrange(range, with: compact)
                }
            }
        }

        // 2. Collapse additive spoken thousand splits like "1000 522" -> "1522", "2000 450" -> "2450"
        if let addThousandRegex = try? NSRegularExpression(pattern: #"\b([1-9]\d*000) ([1-9]\d{0,2})\b"#) {
            let matches = addThousandRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                if let fullRange = Range(match.range, in: text),
                   let r1 = Range(match.range(at: 1), in: text),
                   let r2 = Range(match.range(at: 2), in: text),
                   let a = Int(text[r1]),
                   let b = Int(text[r2]),
                   a >= 1000, a % 1000 == 0, b < 1000 {
                    text.replaceSubrange(fullRange, with: String(a + b))
                }
            }
        }

        // 3. Collapse additive spoken hundred splits like "500 22" -> "522"
        if let addHundredRegex = try? NSRegularExpression(pattern: #"\b([1-9]00) ([1-9]\d?)\b"#) {
            let matches = addHundredRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                if let fullRange = Range(match.range, in: text),
                   let r1 = Range(match.range(at: 1), in: text),
                   let r2 = Range(match.range(at: 2), in: text),
                   let a = Int(text[r1]),
                   let b = Int(text[r2]),
                   a >= 100, a < 1000, a % 100 == 0, b < 100 {
                    text.replaceSubrange(fullRange, with: String(a + b))
                }
            }
        }

        return text
    }

    private func transcribeSingleChunk(wavData: Data, prompt: String, model: String, baseURL: String) async throws -> String {
        do {
            return try await sendChatCompletion(wavData: wavData, prompt: prompt, model: model, baseURL: baseURL, disableReasoning: true)
        } catch GemmaTranscriberError.httpError(let code, let detail)
            where code == 400 && detail.localizedCaseInsensitiveContains("reasoning") {
            return try await sendChatCompletion(wavData: wavData, prompt: prompt, model: model, baseURL: baseURL, disableReasoning: false)
        }
    }

    private func sendChatCompletion(
        wavData: Data,
        prompt: String,
        model: String,
        baseURL: String,
        disableReasoning: Bool
    ) async throws -> String {
        guard let url = URL(string: normalizedBaseURL(baseURL) + "/v1/chat/completions") else {
            throw GemmaTranscriberError.invalidEndpoint
        }

        let audioBase64 = wavData.base64EncodedString()
        var payload: [String: Any] = [
            "model": model,
            "temperature": 0.0,
            "messages": [
                [
                    "role": "system",
                    "content": prompt
                ],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Transcribe only what was spoken in this audio."],
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": audioBase64,
                                "format": "wav"
                            ]
                        ]
                    ]
                ]
            ]
        ]
        if disableReasoning {
            payload["reasoning_effort"] = "none"
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let errText = String(data: data, encoding: .utf8) ?? "Unbekannte Antwort"
            throw GemmaTranscriberError.httpError(status, errText)
        }

        let parsed = try JSONDecoder().decode(OpenAIChatCompletionResponse.self, from: data)
        return parsed.choices.first?.message.content ?? ""
    }

    private func normalizedBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    nonisolated static func stripLeakedPromptArtifacts(_ input: String) -> String {
        var text = input
        let patterns = [
            #"(?im)(?:^|\s*)(?:Personal vocabulary,?\s*jargon(?:,?\s*(?:&|and)\s*names)?[^\n]*|\[?Spelling reference[^\n\]]*\]?)\.?"#,
            #"(?is)\s*The meeting is scheduled for three o['’]clock on Tuesday at the main office\.(?:\s*Please bring your reports and be prepared to discuss your findings\.)?"#,
            #"(?is)\s*Please bring your reports and be prepared to discuss your findings\.?"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat) {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: ""
                )
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cleanTranscript(_ raw: String) -> String {
        var text = Self.stripLeakedPromptArtifacts(raw)
        // Strip accidental surrounding quotes if a model adds them
        if text.count >= 2,
           (text.hasPrefix("\"") && text.hasSuffix("\"")) ||
           (text.hasPrefix("„") && text.hasSuffix("“")) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}

private struct OllamaTagsResponse: Decodable {
    struct ModelEntry: Decodable {
        let name: String
    }
    let models: [ModelEntry]
}

private struct OpenAIChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
    }
    let choices: [Choice]
}
