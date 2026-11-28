import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SpeakEasyWidgetEntry: TimelineEntry {
    let date: Date
    let activeIconName: String?
    let statusText: String?

    static func currentSnapshot() -> SpeakEasyWidgetEntry {
        let live = Activity<SpeakEasyRecordingAttributes>.activities.first
        let state = live?.content.state
        let icon = (state?.isRecording == true) ? state?.iconName : nil
        return SpeakEasyWidgetEntry(
            date: Date(),
            activeIconName: icon,
            statusText: state?.statusText
        )
    }
}

struct SpeakEasyTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> SpeakEasyWidgetEntry {
        SpeakEasyWidgetEntry(date: Date(), activeIconName: nil, statusText: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (SpeakEasyWidgetEntry) -> Void) {
        completion(SpeakEasyWidgetEntry.currentSnapshot())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SpeakEasyWidgetEntry>) -> Void) {
        completion(Timeline(entries: [SpeakEasyWidgetEntry.currentSnapshot()], policy: .never))
    }
}

struct SpeakEasyQuickWidgetView: View {
    let entry: SpeakEasyWidgetEntry
    @Environment(\.widgetFamily) var family

    private var isQuickActive: Bool { entry.activeIconName == "mic.fill" }
    private var isLabActive: Bool { entry.activeIconName == "person.2.fill" || entry.activeIconName == "flask.fill" }

    private var widgetGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.92, green: 0.39, blue: 0.03),
                Color(red: 0.78, green: 0.25, blue: 0.01)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        switch family {
        case .systemSmall:
            if isQuickActive {
                Button(intent: StopActiveRecordingIntent()) {
                    smallBody
                }
                .buttonStyle(.plain)
                .containerBackground(for: .widget) { widgetGradient }
            } else {
                smallBody
                    .widgetURL(URL(string: "speakeasy://start-quick")!)
                    .containerBackground(for: .widget) { widgetGradient }
            }

        default:
            mediumBody
                .containerBackground(for: .widget) { widgetGradient }
        }
    }

    private var smallBody: some View {
        ZStack {
            Circle()
                .stroke(isQuickActive ? Color.black.opacity(0.65) : .white.opacity(0.32), lineWidth: isQuickActive ? 4 : 3)
                .frame(width: 96, height: 96)
            Circle()
                .fill(isQuickActive ? Color.black : .white.opacity(0.20))
                .frame(width: 74, height: 74)
            Image(systemName: isQuickActive ? "stop.fill" : "mic.fill")
                .font(.system(size: isQuickActive ? 30 : 36, weight: .bold))
                .foregroundStyle(.white)

            if isQuickActive {
                Circle()
                    .fill(Color.red)
                    .frame(width: 12, height: 12)
                    .offset(x: 34, y: -34)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mediumBody: some View {
        HStack(spacing: 14) {
            if isQuickActive {
                Button(intent: StopActiveRecordingIntent()) {
                    quickMediumTile
                }
                .buttonStyle(.plain)
            } else {
                Link(destination: URL(string: "speakeasy://start-quick")!) {
                    quickMediumTile
                }
            }

            if isLabActive {
                Button(intent: StopActiveRecordingIntent()) {
                    labMediumTile
                }
                .buttonStyle(.plain)
            } else {
                Link(destination: URL(string: "speakeasy://start-lab")!) {
                    labMediumTile
                }
            }
        }
        .padding(4)
    }

    private var quickMediumTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(isQuickActive ? Color.black.opacity(0.26) : .white.opacity(0.12))
            Circle()
                .stroke(isQuickActive ? Color.black : .white.opacity(0.32), lineWidth: isQuickActive ? 3.5 : 2.5)
                .frame(width: 82, height: 82)
            Circle()
                .fill(isQuickActive ? Color.black : .white.opacity(0.20))
                .frame(width: 64, height: 64)
            Image(systemName: isQuickActive ? "stop.fill" : "mic.fill")
                .font(.system(size: isQuickActive ? 26 : 30, weight: .bold))
                .foregroundStyle(.white)
            if isQuickActive {
                Circle()
                    .fill(Color.red)
                    .frame(width: 10, height: 10)
                    .offset(x: 28, y: -28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var labMediumTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(isLabActive ? Color.black.opacity(0.26) : .white.opacity(0.12))
            Circle()
                .stroke(isLabActive ? Color.black : .white.opacity(0.32), lineWidth: isLabActive ? 3.5 : 2.5)
                .frame(width: 82, height: 82)
            Circle()
                .fill(isLabActive ? Color.black : .white.opacity(0.20))
                .frame(width: 64, height: 64)
            Image(systemName: isLabActive ? "stop.fill" : "person.2.fill")
                .font(.system(size: isLabActive ? 26 : 28, weight: .bold))
                .foregroundStyle(.white)
            if isLabActive {
                Circle()
                    .fill(Color.red)
                    .frame(width: 10, height: 10)
                    .offset(x: 28, y: -28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SpeakEasyQuickWidget: Widget {
    let kind: String = "SpeakEasyQuickWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SpeakEasyTimelineProvider()) { entry in
            SpeakEasyQuickWidgetView(entry: entry)
        }
        .configurationDisplayName("SpeakEasy")
        .description("Mikrofon (Schnelldiktat) oder Meeting / Vorlesung direkt starten.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SpeakEasyRecordingLiveActivity: Widget {
    private let speakEasyOrange = Color(red: 0.90, green: 0.36, blue: 0.02)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeakEasyRecordingAttributes.self) { context in
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 40, height: 40)
                    Image(systemName: context.state.iconName)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.modeTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    HStack(spacing: 6) {
                        Text(context.state.statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                        if context.state.isRecording && !context.state.isPaused {
                            Text(context.state.startedAt, style: .timer)
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    if context.state.isLabMode && context.state.isRecording {
                        Button(intent: TogglePauseRecordingIntent()) {
                            ZStack {
                                Circle()
                                    .fill(Color.black)
                                    .frame(width: 34, height: 34)
                                Image(systemName: context.state.isPaused ? "play.fill" : "pause.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Button(intent: CopyLatestClipIntent()) {
                        ZStack {
                            Circle()
                                .fill(Color.black)
                                .frame(width: 34, height: 34)
                            Image(systemName: "doc.on.doc.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)

                    if context.state.isRecording {
                        Button(intent: StopActiveRecordingIntent()) {
                            ZStack {
                                Circle()
                                    .fill(Color.black)
                                    .frame(width: 34, height: 34)
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        ZStack {
                            Circle()
                                .fill(Color.black)
                                .frame(width: 34, height: 34)
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .activityBackgroundTint(speakEasyOrange)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack {
                        Circle()
                            .fill(Color.black)
                            .frame(width: 32, height: 32)
                        Image(systemName: context.state.iconName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.modeTitle)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                        Text(context.state.statusText)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        Button(intent: CopyLatestClipIntent()) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.body)
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        if context.state.isRecording {
                            Button(intent: StopActiveRecordingIntent()) {
                                Image(systemName: "stop.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(speakEasyOrange)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.iconName)
                    .foregroundStyle(speakEasyOrange)
            } compactTrailing: {
                if context.state.isRecording {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                } else {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                }
            } minimal: {
                Image(systemName: context.state.iconName)
                    .foregroundStyle(speakEasyOrange)
            }
        }
    }
}

@available(iOS 18.0, *)
struct SpeakEasyQuickControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.fs.speakeasy.control.quick") {
            ControlWidgetButton(action: ToggleQuickDictateIntent()) {
                Label("Schnelldiktat", systemImage: "mic.fill")
            }
        }
        .displayName("SpeakEasy Schnelldiktat")
        .description("Startet oder stoppt Schnelldiktat im Hintergrund.")
    }
}

@available(iOS 18.0, *)
struct SpeakEasyLabControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.fs.speakeasy.control.lab") {
            ControlWidgetButton(action: ToggleLabRecordingIntent()) {
                Label("Meeting / Vorlesung", systemImage: "person.2.fill")
            }
        }
        .displayName("SpeakEasy Meeting / Vorlesung")
        .description("Startet oder stoppt Meeting / Vorlesung Aufnahme.")
    }
}

@main
struct SpeakEasyWidgetBundle: WidgetBundle {
    var body: some Widget {
        SpeakEasyQuickWidget()
        SpeakEasyRecordingLiveActivity()
        SpeakEasyQuickControl()
        SpeakEasyLabControl()
    }
}
