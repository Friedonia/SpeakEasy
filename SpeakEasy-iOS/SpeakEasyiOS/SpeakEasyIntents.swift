import ActivityKit
import AppIntents
import Foundation

struct SpeakEasyRecordingAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var modeTitle: String
        var iconName: String
        var statusText: String
        var startedAt: Date
        var isRecording: Bool
        var isPaused: Bool
        var isLabMode: Bool
        var chunkCount: Int
    }

    var sessionID: String
}

/// Pauses or resumes an active Labor / Vorlesung / Meeting recording from the Lock Screen Live Activity.
struct TogglePauseRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Aufnahme pausieren oder fortsetzen"

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
        await iOSAppController.shared.togglePauseLongRecording()
        #endif
        return .result()
    }
}

/// Runs quick voice dictation silently in the main app's background without forcing the app UI to open.
struct ToggleQuickDictateIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Schnelldiktat starten oder stoppen"
    static let description = IntentDescription("Startet oder stoppt das SpeakEasy-Diktat direkt im Hintergrund über das Widget.")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
        await iOSAppController.shared.toggleQuickDictateFromWidget()
        #endif
        return .result()
    }
}

/// Starts or stops long Labor / Vorlesung / Meeting recording directly from the widget or Live Activity.
struct ToggleLabRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Labor / Vorlesung / Meeting starten oder stoppen"
    static let description = IntentDescription("Startet oder stoppt die Langzeitaufnahme direkt über das Widget.")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
        await iOSAppController.shared.toggleLabFromWidget()
        #endif
        return .result()
    }
}

/// Stops whichever SpeakEasy recording is currently active (used by the Live Activity Stop button).
struct StopActiveRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "SpeakEasy Aufnahme stoppen"

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
        await iOSAppController.shared.stopFromWidgetOrLiveActivity()
        #endif
        return .result()
    }
}

/// Copies the latest SpeakEasy transcript / shared Mac clipboard directly onto the iPhone clipboard.
struct CopyLatestClipIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Aktuellstes SpeakEasy-Diktat kopieren"

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
        await iOSAppController.shared.copyLatestFromLiveActivity()
        #endif
        return .result()
    }
}
