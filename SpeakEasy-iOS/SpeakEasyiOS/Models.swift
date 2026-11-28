import Foundation

enum RecordingMode: String, Codable, Sendable {
    case quickDictate
    case labPractical
}

enum iOSSessionKind: String, Codable, CaseIterable, Sendable {
    case labor = "Labor"
    case vorlesung = "Vorlesung"
    case meeting = "Meeting"
    case diktat = "Diktat"

    var displayName: String {
        self == .labor ? "Meeting" : rawValue
    }
}

struct LabSession: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var kind: iOSSessionKind
    var instituteOrContext: String
    let createdAt: Date
    var durationSeconds: Double
    var audioChunkRelativePaths: [String]
    var bookmarkTimestamps: [Double]
    var summaryReportMarkdown: String
    var fullTranscriptText: String
    var isProcessed: Bool
    var syncedToMac: Bool

    init(
        id: UUID = UUID(),
        title: String,
        kind: iOSSessionKind = .meeting,
        instituteOrContext: String = "",
        createdAt: Date = Date(),
        durationSeconds: Double = 0,
        audioChunkRelativePaths: [String] = [],
        bookmarkTimestamps: [Double] = [],
        summaryReportMarkdown: String = "",
        fullTranscriptText: String = "",
        isProcessed: Bool = false,
        syncedToMac: Bool = false
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.instituteOrContext = instituteOrContext
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.audioChunkRelativePaths = audioChunkRelativePaths
        self.bookmarkTimestamps = bookmarkTimestamps
        self.summaryReportMarkdown = summaryReportMarkdown
        self.fullTranscriptText = fullTranscriptText
        self.isProcessed = isProcessed
        self.syncedToMac = syncedToMac
    }

    enum CodingKeys: String, CodingKey {
        case id, title, kind, instituteOrContext, createdAt, durationSeconds
        case audioChunkRelativePaths, bookmarkTimestamps, summaryReportMarkdown
        case fullTranscriptText, isProcessed, syncedToMac
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decodeIfPresent(iOSSessionKind.self, forKey: .kind) ?? .meeting
        instituteOrContext = try c.decodeIfPresent(String.self, forKey: .instituteOrContext) ?? ""
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        audioChunkRelativePaths = try c.decodeIfPresent([String].self, forKey: .audioChunkRelativePaths) ?? []
        bookmarkTimestamps = try c.decodeIfPresent([Double].self, forKey: .bookmarkTimestamps) ?? []
        summaryReportMarkdown = try c.decodeIfPresent(String.self, forKey: .summaryReportMarkdown) ?? ""
        fullTranscriptText = try c.decodeIfPresent(String.self, forKey: .fullTranscriptText) ?? ""
        isProcessed = try c.decodeIfPresent(Bool.self, forKey: .isProcessed) ?? false
        syncedToMac = try c.decodeIfPresent(Bool.self, forKey: .syncedToMac) ?? false
    }

    static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}

struct QuickNote: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var text: String
    var kind: iOSSessionKind
    var durationSeconds: Double
    var audioRelativePath: String?
    var syncedToMac: Bool

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        kind: iOSSessionKind = .diktat,
        durationSeconds: Double,
        audioRelativePath: String? = nil,
        syncedToMac: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.kind = kind
        self.durationSeconds = durationSeconds
        self.audioRelativePath = audioRelativePath
        self.syncedToMac = syncedToMac
    }

    enum CodingKeys: String, CodingKey {
        case id, createdAt, text, kind, durationSeconds, audioRelativePath, syncedToMac
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        text = try c.decode(String.self, forKey: .text)
        kind = try c.decodeIfPresent(iOSSessionKind.self, forKey: .kind) ?? .diktat
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        audioRelativePath = try c.decodeIfPresent(String.self, forKey: .audioRelativePath)
        syncedToMac = try c.decodeIfPresent(Bool.self, forKey: .syncedToMac) ?? false
    }
}
