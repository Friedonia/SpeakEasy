import Foundation

enum WidgetPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case readyToCopy
}

enum RecordsSectionTab: String, CaseIterable, Sendable {
    case verlauf = "Verlauf"
    case personen = "Personen-Kartei"
    case vorlesungen = "Meetings & Vorlesungen"
    case woerterbuch = "Wörterbuch"
    case ideen = "Ideen & Kategorien"
    case kalender = "Kalender"
    case tagesberichte = "Tagesberichte"
}

struct CalendarReminderCandidate: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var isoDate: String      // YYYY-MM-DD
    var timeString: String?  // HH:mm or nil
    var isAllDay: Bool
    var spokenExcerpt: String
    var addedToCalendarName: String?
    var eventIdentifier: String?

    init(
        id: UUID = UUID(),
        title: String,
        isoDate: String,
        timeString: String? = nil,
        isAllDay: Bool = true,
        spokenExcerpt: String,
        addedToCalendarName: String? = nil,
        eventIdentifier: String? = nil
    ) {
        self.id = id
        self.title = title
        self.isoDate = isoDate
        self.timeString = timeString
        self.isAllDay = isAllDay
        self.spokenExcerpt = spokenExcerpt
        self.addedToCalendarName = addedToCalendarName
        self.eventIdentifier = eventIdentifier
    }
}

struct TranscriptRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var text: String
    let model: String
    let durationSeconds: Double
    var savedExplicitly: Bool
    var attachments: [String]
    var attachmentPaths: [String]

    // Enriched local Gemma intelligence metadata
    var title: String?
    var summary: String?
    var category: String?
    var isAnalyzed: Bool
    var extractedReminders: [CalendarReminderCandidate]

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        model: String,
        durationSeconds: Double,
        savedExplicitly: Bool = false,
        attachments: [String] = [],
        attachmentPaths: [String] = [],
        title: String? = nil,
        summary: String? = nil,
        category: String? = nil,
        isAnalyzed: Bool = false,
        extractedReminders: [CalendarReminderCandidate] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.model = model
        self.durationSeconds = durationSeconds
        self.savedExplicitly = savedExplicitly
        self.attachments = attachments
        self.attachmentPaths = attachmentPaths
        self.title = title
        self.summary = summary
        self.category = category
        self.isAnalyzed = isAnalyzed
        self.extractedReminders = extractedReminders
    }

    enum CodingKeys: String, CodingKey {
        case id, createdAt, text, model, durationSeconds, savedExplicitly
        case attachments, attachmentPaths
        case title, summary, category, isAnalyzed, extractedReminders
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        text = try c.decode(String.self, forKey: .text)
        model = try c.decode(String.self, forKey: .model)
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        savedExplicitly = try c.decode(Bool.self, forKey: .savedExplicitly)
        attachments = try c.decodeIfPresent([String].self, forKey: .attachments) ?? []
        attachmentPaths = try c.decodeIfPresent([String].self, forKey: .attachmentPaths) ?? []
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        isAnalyzed = try c.decodeIfPresent(Bool.self, forKey: .isAnalyzed) ?? false
        extractedReminders = try c.decodeIfPresent([CalendarReminderCandidate].self, forKey: .extractedReminders) ?? []
    }
}

struct LongTopicSummary: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let category: String
    let summary: String
    let sourceRecordID: UUID?

    init(
        id: UUID = UUID(),
        title: String,
        category: String,
        summary: String,
        sourceRecordID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.summary = summary
        self.sourceRecordID = sourceRecordID
    }
}

struct DailySummaryDoc: Identifiable, Codable, Equatable, Sendable {
    var id: String { dateKey }
    let dateKey: String // YYYY-MM-DD
    let createdAt: Date
    let overviewSummary: String
    let longTopicSummaries: [LongTopicSummary]
    let markdownFilePath: String
    let recordCount: Int
}

struct IdeaSearchMatch: Identifiable, Equatable, Sendable {
    var id: UUID { record.id }
    let record: TranscriptRecord
    let relevanceReason: String
    let confidence: String
}

struct IdeaSearchResponse: Equatable, Sendable {
    let query: String
    let hasMatch: Bool
    let summaryMessage: String
    let matches: [IdeaSearchMatch]
}

// MARK: - Personal Jargon Dictionary, Lectures/Meetings & People CRM

struct PersonalVocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var term: String
    var aliases: [String]
    var category: String
    var notes: String
    var usageCount: Int
    var lastUsedAt: Date
    var isPinned: Bool

    init(
        id: UUID = UUID(),
        term: String,
        aliases: [String] = [],
        category: String = "Jargon",
        notes: String = "",
        usageCount: Int = 1,
        lastUsedAt: Date = Date(),
        isPinned: Bool = false
    ) {
        self.id = id
        self.term = term
        self.aliases = aliases
        self.category = category
        self.notes = notes
        self.usageCount = usageCount
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
    }
}

enum StudySessionKind: String, Codable, CaseIterable, Sendable {
    case labor = "Labor"
    case vorlesung = "Vorlesung"
    case meeting = "Meeting"
}

struct StudyOrMeetingSession: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var kind: StudySessionKind
    let createdAt: Date
    var lastAccessedAt: Date
    var durationSeconds: Double
    var summary: String
    var keyPoints: [String]
    var actionItems: [String]
    var participants: [String]
    var rawTranscript: String
    var sourceRecordID: UUID?
    var isMonthlyCondensed: Bool
    var condensedAt: Date?
    var markdownFilePath: String?

    init(
        id: UUID = UUID(),
        title: String,
        kind: StudySessionKind,
        createdAt: Date = Date(),
        lastAccessedAt: Date? = nil,
        durationSeconds: Double = 0,
        summary: String,
        keyPoints: [String] = [],
        actionItems: [String] = [],
        participants: [String] = [],
        rawTranscript: String,
        sourceRecordID: UUID? = nil,
        isMonthlyCondensed: Bool = false,
        condensedAt: Date? = nil,
        markdownFilePath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt ?? createdAt
        self.durationSeconds = durationSeconds
        self.summary = summary
        self.keyPoints = keyPoints
        self.actionItems = actionItems
        self.participants = participants
        self.rawTranscript = rawTranscript
        self.sourceRecordID = sourceRecordID
        self.isMonthlyCondensed = isMonthlyCondensed
        self.condensedAt = condensedAt
        self.markdownFilePath = markdownFilePath
    }
}

struct PersonInteractionEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let date: Date
    var source: String
    var summary: String
    var rawText: String
    var sourceRecordID: UUID?

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        source: String,
        summary: String,
        rawText: String,
        sourceRecordID: UUID? = nil
    ) {
        self.id = id
        self.date = date
        self.source = source
        self.summary = summary
        self.rawText = rawText
        self.sourceRecordID = sourceRecordID
    }
}

struct PersonCard: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var officialName: String
    var nicknames: [String]
    var relationshipCategory: String
    var birthday: String?
    var likesAndHighlights: [String]
    var factsAndNotes: [String]
    var knownConnections: [String]
    var interactions: [PersonInteractionEntry]
    var lastMentionedAt: Date

    init(
        id: UUID = UUID(),
        officialName: String,
        nicknames: [String] = [],
        relationshipCategory: String = "Bekannte",
        birthday: String? = nil,
        likesAndHighlights: [String] = [],
        factsAndNotes: [String] = [],
        knownConnections: [String] = [],
        interactions: [PersonInteractionEntry] = [],
        lastMentionedAt: Date = Date()
    ) {
        self.id = id
        self.officialName = officialName
        self.nicknames = nicknames
        self.relationshipCategory = relationshipCategory
        self.birthday = birthday
        self.likesAndHighlights = likesAndHighlights
        self.factsAndNotes = factsAndNotes
        self.knownConnections = knownConnections
        self.interactions = interactions
        self.lastMentionedAt = lastMentionedAt
    }

    var allKnownNames: [String] {
        ([officialName] + nicknames).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var displayTitle: String {
        let extra = nicknames.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.caseInsensitiveCompare(officialName) != .orderedSame }
        if extra.isEmpty { return officialName }
        return "\(officialName) (\(extra.joined(separator: ", ")))"
    }

    func matchesName(_ candidate: String) -> Bool {
        let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return false }
        return allKnownNames.contains { $0.lowercased() == clean }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let defaultModel = "gemma4:e2b"
    static let defaultOllamaURL = "http://localhost:11434"
    static var defaultWatchPath: String {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path
    }

    @Published var selectedModel: String {
        didSet { UserDefaults.standard.set(selectedModel, forKey: "selectedModel") }
    }

    @Published var ollamaBaseURL: String {
        didSet { UserDefaults.standard.set(ollamaBaseURL, forKey: "ollamaBaseURL") }
    }

    @Published var autoStartOllama: Bool {
        didSet { UserDefaults.standard.set(autoStartOllama, forKey: "autoStartOllama") }
    }

    @Published var autoCopyOnFinish: Bool {
        didSet { UserDefaults.standard.set(autoCopyOnFinish, forKey: "autoCopyOnFinish") }
    }

    @Published var photoWatchPath: String {
        didSet { UserDefaults.standard.set(photoWatchPath, forKey: "photoWatchPath") }
    }

    init() {
        let savedModel = UserDefaults.standard.string(forKey: "selectedModel")
        self.selectedModel = (savedModel?.isEmpty == false) ? savedModel! : Self.defaultModel

        let savedURL = UserDefaults.standard.string(forKey: "ollamaBaseURL")
        self.ollamaBaseURL = (savedURL?.isEmpty == false) ? savedURL! : Self.defaultOllamaURL

        if UserDefaults.standard.object(forKey: "autoStartOllama") != nil {
            self.autoStartOllama = UserDefaults.standard.bool(forKey: "autoStartOllama")
        } else {
            self.autoStartOllama = true
        }

        self.autoCopyOnFinish = UserDefaults.standard.bool(forKey: "autoCopyOnFinish")

        let savedWatch = UserDefaults.standard.string(forKey: "photoWatchPath")
        self.photoWatchPath = (savedWatch?.isEmpty == false) ? savedWatch! : Self.defaultWatchPath
    }
}
