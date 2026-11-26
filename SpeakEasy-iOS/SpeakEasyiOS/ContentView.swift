import SwiftUI
import UIKit

extension Color {
    static let speakEasyOrangeTop = Color(red: 0.92, green: 0.39, blue: 0.03)
    static let speakEasyOrangeBottom = Color(red: 0.78, green: 0.25, blue: 0.01)
}

struct ContentView: View {
    @EnvironmentObject var controller: iOSAppController
    @ObservedObject var recorder: LabAudioRecorder
    @ObservedObject var storage: iOSStorageManager
    @ObservedObject var macSync: MacSyncClient

    var body: some View {
        TabView(selection: $controller.selectedTab) {
            RecordDashboardView()
                .tabItem { Label("Aufnehmen", systemImage: "mic.circle.fill") }
                .tag(MainTab.record)

            ReportsFeedView()
                .tabItem { Label("Berichte", systemImage: "doc.text.fill") }
                .tag(MainTab.reports)

            MacSyncView()
                .tabItem { Label("Mac Sync", systemImage: "laptopcomputer.and.iphone") }
                .tag(MainTab.macSync)
        }
        .tint(Color.speakEasyOrangeTop)
        .alert("Hinweis", isPresented: Binding(
            get: { controller.errorMessage != nil },
            set: { if !$0 { controller.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }
}

// MARK: - Tab 1: Rock-Solid Non-Wobbling Shazam Tap-to-Dictate + Live Mac Clipboard

private struct RecordDashboardView: View {
    @EnvironmentObject var controller: iOSAppController
    @State private var isBreathing = false

    private var isLongMode: Bool {
        controller.recorder.isRecording
            ? controller.recorder.activeMode == .labPractical
            : controller.selectedMode == .labPractical
    }

    private var isActivelyRecording: Bool {
        controller.recorder.isRecording && !controller.recorder.isPaused
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // Very subtle breathing orange glow across background while actively recording
                if isActivelyRecording {
                    RadialGradient(
                        colors: [
                            Color.speakEasyOrangeTop.opacity(isBreathing ? 0.16 : 0.05),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 20,
                        endRadius: 340
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                VStack(spacing: 14) {
                // Compact MacBook Status Pill
                HStack(spacing: 6) {
                    Circle()
                        .fill(controller.macSync.isConnected ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(controller.macSync.isConnected ? "MacBook verbunden" : "Lokal")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())

                Picker("Modus", selection: $controller.selectedMode) {
                    Text("Diktat").tag(RecordingMode.quickDictate)
                    Text("Labor / Meeting").tag(RecordingMode.labPractical)
                }
                .pickerStyle(.segmented)
                .disabled(controller.recorder.isRecording)
                .padding(.horizontal)

                if isLongMode && !controller.recorder.isRecording {
                    TextField("Titel optional", text: $controller.sessionTitleInput)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal)
                }

                // Strictly fixed 236x236 box so rings/button NEVER shift surrounding layout (zero wobble!)
                ZStack {
                    ForEach(0..<3, id: \.self) { idx in
                        let baseSize: CGFloat = 178 + CGFloat(idx) * 24
                        let levelBoost: CGFloat = controller.recorder.isRecording
                            ? 1.0 + CGFloat(controller.recorder.audioLevel) * 0.12
                            : 1.0
                        Circle()
                            .stroke(
                                Color.speakEasyOrangeTop.opacity(controller.recorder.isRecording ? 0.34 - Double(idx) * 0.08 : 0.16),
                                lineWidth: 2.0
                            )
                            .frame(width: baseSize, height: baseSize)
                            .scaleEffect(levelBoost)
                            .animation(.linear(duration: 0.08), value: controller.recorder.audioLevel)
                    }

                    if controller.isTranscribingQuick || controller.isProcessingSession {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Color.speakEasyOrangeTop)
                            .scaleEffect(2.4)
                    }

                    Button {
                        Task { await controller.toggleActiveRecording() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: controller.recorder.isRecording ? [.red, .orange] : [.speakEasyOrangeTop, .speakEasyOrangeBottom],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 162, height: 162)
                                .shadow(
                                    color: Color.speakEasyOrangeTop.opacity(isActivelyRecording ? (isBreathing ? 0.55 : 0.24) : 0.34),
                                    radius: isActivelyRecording ? (isBreathing ? 24 : 12) : 14,
                                    y: 6
                                )
                                .scaleEffect(isActivelyRecording ? (isBreathing ? 1.045 : 0.985) : 1.0)

                            Image(systemName: controller.recorder.isRecording ? "stop.fill" : (isLongMode ? "flask.fill" : "mic.fill"))
                                .font(.system(size: 50, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isTranscribingQuick || controller.isProcessingSession)
                }
                .frame(width: 236, height: 236)

                if !headlineText.isEmpty {
                    Text(headlineText)
                        .font(.headline)
                        .foregroundStyle(controller.recorder.isPaused ? .orange : .primary)
                }

                if controller.recorder.isRecording && isLongMode {
                    HStack(spacing: 12) {
                        Button {
                            Task { await controller.togglePauseLongRecording() }
                        } label: {
                            Label(
                                controller.recorder.isPaused ? "Fortsetzen" : "Pause",
                                systemImage: controller.recorder.isPaused ? "play.fill" : "pause.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(controller.recorder.isPaused ? .green : .black)

                        Button {
                            controller.addBookmark()
                        } label: {
                            Label("★ (\(controller.recorder.bookmarks.count))", systemImage: "bookmark.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.speakEasyOrangeTop)
                    }
                }

                if let badge = controller.quickFeedbackMessage {
                    Label(badge, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.12), in: Capsule())
                }

                // Compact one-tap Clipboard card (tap anywhere to copy first-sentence summary)
                if !controller.sharedLatestText.isEmpty {
                    Button {
                        Task { await controller.copyLatestSharedClipboard() }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Clipboard")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(firstSentenceSummary(controller.sharedLatestText))
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(Color.speakEasyOrangeTop)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            }
            .navigationTitle("SpeakEasy")
            .onChange(of: isActivelyRecording) { _, active in
                if active {
                    withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                        isBreathing = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.25)) {
                        isBreathing = false
                    }
                }
            }
            .onAppear {
                if isActivelyRecording {
                    withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                        isBreathing = true
                    }
                }
            }
        }
    }

    private func firstSentenceSummary(_ raw: String) -> String {
        let singleLine = raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let dotIdx = singleLine.firstIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }),
           singleLine.distance(from: singleLine.startIndex, to: dotIdx) <= 85 {
            return String(singleLine[...dotIdx])
        }
        return String(singleLine.prefix(75))
    }

    private var headlineText: String {
        if controller.isTranscribingQuick || controller.isProcessingSession {
            return "Übertrage…"
        }
        if controller.recorder.isRecording {
            if controller.recorder.isPaused { return "Pausiert" }
            return isLongMode ? "Aufnahme läuft (\(controller.recorder.chunkCount))" : "Läuft…"
        }
        return ""
    }
}

// MARK: - Tab 2: Reports & Quick Notes Feed

private struct ReportsFeedView: View {
    @EnvironmentObject var controller: iOSAppController

    var body: some View {
        NavigationStack {
            Group {
                if controller.storage.labSessions.isEmpty && controller.storage.quickNotes.isEmpty {
                    ContentUnavailableView(
                        "Noch keine Aufnahmen",
                        systemImage: "tray",
                        description: Text("Alle Diktate, Laborberichte, Vorlesungen & Meetings erscheinen hier – und übertragen sich automatisch an dein MacBook.")
                    )
                } else {
                    List {
                        if controller.isProcessingSession {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Bericht wird erstellt & synchronisiert…")
                                    .font(.subheadline)
                            }
                        }

                        if !controller.storage.labSessions.isEmpty {
                            Section("Laborberichte, Vorlesungen & Meetings") {
                                ForEach(controller.storage.labSessions) { session in
                                    NavigationLink {
                                        SessionDetailView(session: session)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack {
                                                Text(session.kind.rawValue)
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(Color.speakEasyOrangeTop.opacity(0.16), in: Capsule())
                                                    .foregroundStyle(Color.speakEasyOrangeTop)
                                                Text(session.title)
                                                    .font(.headline)
                                                Spacer()
                                                Image(systemName: session.syncedToMac ? "checkmark.icloud.fill" : "clock")
                                                    .font(.caption)
                                                    .foregroundStyle(session.syncedToMac ? .green : .orange)
                                            }
                                            HStack {
                                                if !session.instituteOrContext.isEmpty {
                                                    Text(session.instituteOrContext)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                                Text(LabSession.formatTimestamp(session.durationSeconds))
                                                    .monospacedDigit()
                                            }
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        }
                                        .padding(.vertical, 3)
                                    }
                                }
                            }
                        }

                        if !controller.storage.quickNotes.isEmpty {
                            Section("Diktate") {
                                ForEach(controller.storage.quickNotes) { note in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(note.text)
                                            .font(.subheadline)
                                            .textSelection(.enabled)
                                        HStack {
                                            Text(note.createdAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            Image(systemName: note.syncedToMac ? "checkmark.circle.fill" : "clock")
                                                .font(.caption2)
                                                .foregroundStyle(note.syncedToMac ? .green : .orange)
                                            Spacer()
                                            Button {
                                                controller.copyText(note.text)
                                            } label: {
                                                Label("Kopieren", systemImage: "doc.on.doc")
                                                    .font(.caption)
                                            }
                                            .buttonStyle(.bordered)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Berichte & Text")
        }
    }
}

private struct SessionDetailView: View {
    @EnvironmentObject var controller: iOSAppController
    let session: LabSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Button {
                        controller.copyText(session.summaryReportMarkdown + "\n\n" + session.fullTranscriptText)
                    } label: {
                        Label("Alles kopieren", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    ShareLink(items: controller.storage.exportAllShareItems(session: session)) {
                        Label("AirDrop → MacBook", systemImage: "laptopcomputer.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.speakEasyOrangeTop)
                }

                    if !session.syncedToMac {
                        Button {
                            Task { await controller.syncSingleSessionToMacNow(sessionID: session.id) }
                        } label: {
                            Label("Jetzt ans MacBook senden & mit Gemma 4 auswerten", systemImage: "laptopcomputer.and.iphone")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.speakEasyOrangeTop)
                        .disabled(controller.isProcessingSession)
                    }

                    if !session.isProcessed && !session.audioChunkRelativePaths.isEmpty {
                        Button {
                            Task { await controller.processSessionOfflineOnPhone(sessionID: session.id) }
                        } label: {
                            Label("Offline direkt auf iPhone transkribieren", systemImage: "iphone.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(controller.isProcessingSession)
                    }

                    Text(session.summaryReportMarkdown)
                    .font(.body)
                    .textSelection(.enabled)

                Divider()

                Text("Vollständiges Transkript")
                    .font(.headline)

                Text(session.fullTranscriptText.isEmpty ? "Wird auf dem Mac ausgewertet (oder oben Offline auf iPhone starten)." : session.fullTranscriptText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding()
        }
        .navigationTitle("[\(session.kind.rawValue)] \(session.title)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Tab 3: Automatic Mac Connection & Sync Settings

private struct MacSyncView: View {
    @EnvironmentObject var controller: iOSAppController
    @State private var manualStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Automatische MacBook-Verbindung (Bonjour WLAN)") {
                    Toggle("Automatisch an MacBook senden", isOn: $controller.autoMacSyncEnabled)
                    LabeledContent("Status") {
                        Text(
                            controller.macSync.isConnected
                                ? "Verbunden mit \(controller.macSync.connectedMacName ?? "MacBook")"
                                : "Suche MacBook im WLAN…"
                        )
                        .foregroundStyle(controller.macSync.isConnected ? .green : .orange)
                    }
                    Button("Jetzt neu suchen & ausstehende senden") {
                        controller.macSync.startBrowsing()
                        Task {
                            await controller.refreshSharedClipboard()
                            await controller.flushPendingSyncToMac()
                        }
                    }
                }

                Section("Fallback: Direkte IP (nur falls Campus-WLAN Bonjour blockiert)") {
                    TextField("z. B. 192.168.1.42:48732", text: $controller.macManualHost)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Manuell verbinden & testen") {
                        Task {
                            let ok = await controller.macSync.testManualHost(controller.macManualHost)
                            manualStatus = ok ? "Verbunden!" : "Keine Antwort auf Port 48732"
                        }
                    }
                    if let manualStatus {
                        Text(manualStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Energie-Modus & Geteiltes Clipboard") {
                    Text("Aufnahmen laufen extrem akkuschonend auf dem iPhone (ohne KI/SFSpeech-Dauerlast). Die gesamte Gemma 4 Transkription, Laborberichte, Kategorisierung & das geteilte Clipboard passieren automatisch auf deinem MacBook im WLAN.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Mac Sync")
        }
    }
}
