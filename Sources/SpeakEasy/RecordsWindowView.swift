import AppKit
import EventKit
import SwiftUI

struct RecordsWindowView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var store: RecordsStore
    @ObservedObject var memoryStore: PersonalMemoryStore
    @ObservedObject var calendarManager: CalendarManager

    @State private var searchText = ""
    @State private var filterMode: FilterMode = .all
    @State private var selectedCategory: String = "Alle"
    @State private var copiedID: UUID?

    init(controller: AppController, store: RecordsStore, calendarManager: CalendarManager) {
        self._controller = ObservedObject(wrappedValue: controller)
        self._store = ObservedObject(wrappedValue: store)
        self._memoryStore = ObservedObject(wrappedValue: controller.memoryStore)
        self._calendarManager = ObservedObject(wrappedValue: calendarManager)
    }

    enum FilterMode: String, CaseIterable {
        case all = "Alle"
        case savedOnly = "Mit Floppy gespeichert"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let banner = controller.statusBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.subheadline)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.10))
                Divider()
            }

            switch controller.selectedRecordsTab {
            case .verlauf:
                verlaufTab
            case .personen:
                PersonenTabView(controller: controller, memoryStore: memoryStore)
            case .vorlesungen:
                SessionsTabView(controller: controller, memoryStore: memoryStore)
            case .woerterbuch:
                VocabularyTabView(controller: controller, memoryStore: memoryStore)
            case .ideen:
                ideenTab
            case .kalender:
                kalenderTab
            case .tagesberichte:
                tagesberichteTab
            }
        }
        .frame(minWidth: 860, minHeight: 580)
        .onAppear {
            Task {
                _ = await calendarManager.requestAccessAndLoad()
            }
        }
    }

    // MARK: - Header & Tab Bar

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SpeakEasy Records")
                        .font(.title2.bold())
                    Text("1-Tages-Log (records.txt) · Lokale Gemma-Kategorisierung · Kalender & Tagesberichte")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if controller.isAnalyzingRecords || controller.isRollingUpDays {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    Task { await controller.analyzeAllPendingRecords() }
                } label: {
                    Label("Alle kategorisieren", systemImage: "sparkles")
                }
                .disabled(controller.isAnalyzingRecords)

                Button {
                    NSWorkspace.shared.open(store.textFileURL)
                } label: {
                    Label("records.txt", systemImage: "doc.text")
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([store.directoryURL])
                } label: {
                    Label("Ordner", systemImage: "folder")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(RecordsSectionTab.allCases, id: \.self) { tab in
                        let selected = controller.selectedRecordsTab == tab
                        Button {
                            controller.selectedRecordsTab = tab
                        } label: {
                            Text(tabLabel(for: tab))
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Color.orange : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func tabLabel(for tab: RecordsSectionTab) -> String {
        switch tab {
        case .verlauf:
            return "Verlauf (\(store.records.count))"
        case .personen:
            return "Personen (\(memoryStore.people.count))"
        case .vorlesungen:
            return "Meetings & Vorlesungen (\(memoryStore.sessions.count))"
        case .woerterbuch:
            return "Wörterbuch (\(memoryStore.vocabulary.count))"
        case .ideen:
            return "Ideen (\(store.allCategories.count))"
        case .kalender:
            return "Kalender (\(store.calendarEntries.count))"
        case .tagesberichte:
            return "Tagesberichte (\(store.dailySummaries.count))"
        }
    }

    // MARK: - Tab 1: Verlauf

    private var filteredHistoryRecords: [TranscriptRecord] {
        store.records.filter { record in
            if filterMode == .savedOnly && !record.savedExplicitly {
                return false
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            return record.text.localizedCaseInsensitiveContains(q)
                || (record.title?.localizedCaseInsensitiveContains(q) ?? false)
                || (record.summary?.localizedCaseInsensitiveContains(q) ?? false)
                || (record.category?.localizedCaseInsensitiveContains(q) ?? false)
                || record.attachments.joined(separator: " ").localizedCaseInsensitiveContains(q)
        }
    }

    private var verlaufTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Im Verlauf suchen…", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

                Picker("Filter", selection: $filterMode) {
                    ForEach(FilterMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filteredHistoryRecords.isEmpty {
                ContentUnavailableView(
                    store.records.isEmpty ? "Noch keine Aufzeichnungen" : "Keine Treffer",
                    systemImage: "waveform",
                    description: Text(
                        store.records.isEmpty
                            ? "Klicke im SpeakEasy-Widget auf das Mikrofon, um deine erste Sprachnotiz aufzunehmen."
                            : "Passe deinen Suchbegriff oder Filter an."
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(filteredHistoryRecords) { record in
                        RecordRowView(
                            record: record,
                            isCopied: copiedID == record.id,
                            people: memoryStore.people,
                            onCopy: { copyRecordText(record) },
                            onToggleSave: { store.markSavedExplicitly(id: record.id) },
                            onAnalyze: { Task { await controller.analyzeRecord(id: record.id) } },
                            onUpdateText: { newText in
                                controller.updateRecordTextAndLearn(recordID: record.id, correctedText: newText)
                            },
                            onAssignToPerson: { personID in
                                Task {
                                    await controller.saveTextMessageForPerson(personID: personID, text: record.text, alsoAnalyzeWithGemma: false)
                                }
                            },
                            onDelete: { store.deleteRecord(id: record.id) }
                        )
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Tab 2: Ideen, Kategorien & Lokale Sprach-Ideensuche

    private var ideenTab: some View {
        VStack(spacing: 0) {
            // Voice & Semantic Idea Search Box
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "lightbulb.max.fill")
                            .foregroundStyle(.orange)
                        TextField("Idee beschreiben oder suchen (z. B. Film über Nonnenfahrräder)…", text: $controller.ideaSearchQuery)
                            .textFieldStyle(.plain)
                            .onSubmit {
                                Task { await controller.performIdeaSearch() }
                            }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        controller.toggleVoiceIdeaSearch()
                    } label: {
                        Label(
                            controller.isVoiceSearching ? "Stopp & Suchen" : "Per Sprache suchen",
                            systemImage: controller.isVoiceSearching ? "stop.circle.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.isVoiceSearching ? .red : .orange)
                    .disabled(controller.isSearchingIdeas)

                    Button {
                        Task { await controller.performIdeaSearch() }
                    } label: {
                        if controller.isSearchingIdeas {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("KI-Suche", systemImage: "sparkle.magnifyingglass")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.ideaSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.isSearchingIdeas)

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([store.ideasDirectoryURL])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Ideen-Ordner im Finder öffnen")
                }

                // Semantic AI Search Result Card
                if let resp = controller.ideaSearchResponse {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: resp.hasMatch ? "checkmark.seal.fill" : "sparkles")
                                .foregroundStyle(resp.hasMatch ? .green : .secondary)
                            Text(resp.summaryMessage)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Zurücksetzen") {
                                controller.ideaSearchResponse = nil
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                        }

                        if !resp.matches.isEmpty {
                            ForEach(resp.matches) { match in
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(match.record.title ?? "Idee")
                                                .font(.subheadline.bold())
                                            if let cat = match.record.category {
                                                Text(cat)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.orange.opacity(0.18), in: Capsule())
                                                    .foregroundStyle(.orange)
                                            }
                                            Text("Relevanz: \(match.confidence)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(match.relevanceReason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(match.record.summary ?? match.record.text)
                                            .font(.caption)
                                            .lineLimit(3)
                                    }
                                    Spacer()
                                    Button("Kopieren") {
                                        copyRecordText(match.record)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                }
                                .padding(8)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                // Category Chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        CategoryChip(
                            title: "Alle (\(store.records.count))",
                            isSelected: selectedCategory == "Alle"
                        ) {
                            selectedCategory = "Alle"
                        }

                        ForEach(store.allCategories, id: \.self) { cat in
                            let count = store.records.filter { $0.category == cat }.count
                            CategoryChip(
                                title: "\(cat) (\(count))",
                                isSelected: selectedCategory == cat
                            ) {
                                selectedCategory = cat
                            }
                        }
                    }
                }
            }
            .padding(14)

            Divider()

            let categoryRecords = store.records.filter { rec in
                if selectedCategory != "Alle" && rec.category != selectedCategory {
                    return false
                }
                let q = controller.ideaSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty || controller.ideaSearchResponse != nil {
                    return true
                }
                return rec.text.localizedCaseInsensitiveContains(q)
                    || (rec.title?.localizedCaseInsensitiveContains(q) ?? false)
                    || (rec.summary?.localizedCaseInsensitiveContains(q) ?? false)
                    || (rec.category?.localizedCaseInsensitiveContains(q) ?? false)
            }

            if categoryRecords.isEmpty {
                ContentUnavailableView(
                    "Noch keine kategorisierten Ideen",
                    systemImage: "tray",
                    description: Text("Klicke oben auf „Alle kategorisieren“ oder speichere eine neue Sprachnotiz mit der Floppy-Disk.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(categoryRecords) { rec in
                        IdeaCardRow(
                            record: rec,
                            isCopied: copiedID == rec.id,
                            onCopy: { copyRecordText(rec) },
                            onAnalyze: { Task { await controller.analyzeRecord(id: rec.id) } }
                        )
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Tab 3: Kalender-Erinnerungen (EventKit)

    private var kalenderTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Erkannte Daten & Termine aus deinen Sprachnotizen")
                        .font(.headline)
                    Text(calendarManager.hasAccess
                        ? "\(calendarManager.calendars.count) Kalender verfügbar – wähle pro Termin den Zielkalender."
                        : "Bitte Kalender-Zugriff erlauben, um Termine direkt einzutragen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(calendarManager.hasAccess ? "Kalender aktualisieren" : "Kalender-Zugriff erlauben") {
                    Task { _ = await calendarManager.requestAccessAndLoad() }
                }
            }
            .padding(14)

            Divider()

            let entries = store.calendarEntries
            if entries.isEmpty {
                ContentUnavailableView(
                    "Keine Termine erkannt",
                    systemImage: "calendar.badge.clock",
                    description: Text("Wenn du ein Datum erwähnst (z. B. „am 24.12. Weihnachten“ oder „morgen um 14 Uhr Zahnarzt“), erscheint es hier mit Bezug zu deinem Gesprochenen.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(entries, id: \.reminder.id) { entry in
                        CalendarReminderRow(
                            record: entry.record,
                            reminder: entry.reminder,
                            calendars: calendarManager.calendars,
                            defaultCalendarID: calendarManager.defaultCalendarIdentifier,
                            onAddToCalendar: { title, isoDate, timeStr, isAllDay, calID in
                                store.updateReminderDetails(
                                    recordID: entry.record.id,
                                    reminderID: entry.reminder.id,
                                    title: title,
                                    isoDate: isoDate,
                                    timeString: timeStr,
                                    isAllDay: isAllDay
                                )
                                var updated = entry.reminder
                                updated.title = title
                                updated.isoDate = isoDate
                                updated.timeString = timeStr
                                updated.isAllDay = isAllDay
                                Task {
                                    await controller.addCalendarReminder(
                                        recordID: entry.record.id,
                                        reminder: updated,
                                        calendarIdentifier: calID
                                    )
                                }
                            }
                        )
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Tab 4: Tagesberichte

    private var tagesberichteTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tageszusammenfassungen & lange Themen")
                        .font(.headline)
                    Text("`records.txt` enthält maximal 1 Tag; abgeschlossene Tage und lange Topics werden hier kompakt gebündelt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await controller.rollupDay() }
                } label: {
                    Label("Heute zusammenfassen", systemImage: "text.badge.checkmark")
                }
                .disabled(controller.isRollingUpDays)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([store.dailySummariesDirectoryURL])
                } label: {
                    Label("Ordner", systemImage: "folder")
                }
            }
            .padding(14)

            Divider()

            if store.dailySummaries.isEmpty {
                ContentUnavailableView(
                    "Noch keine Tagesberichte",
                    systemImage: "doc.richtext",
                    description: Text("Nach Ablauf eines Tages oder per „Heute zusammenfassen“ wird hier ein kompakter Tagesbericht erstellt.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.dailySummaries) { doc in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label(doc.dateKey, systemImage: "calendar")
                                    .font(.headline)
                                Text("· \(doc.recordCount) Aufnahmen")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Dokument öffnen") {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: doc.markdownFilePath))
                                }
                                .buttonStyle(.bordered)
                            }

                            Text(doc.overviewSummary)
                                .font(.body)
                                .textSelection(.enabled)

                            if !doc.longTopicSummaries.isEmpty {
                                Divider()
                                Text("Separat zusammengefasste lange Topics:")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                ForEach(doc.longTopicSummaries) { topic in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(topic.title)
                                                .font(.subheadline.bold())
                                            Text(topic.category)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.orange.opacity(0.18), in: Capsule())
                                                .foregroundStyle(.orange)
                                        }
                                        Text(topic.summary)
                                            .font(.callout)
                                            .textSelection(.enabled)
                                    }
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func copyRecordText(_ record: TranscriptRecord) {
        ClipboardManager.copyText(record.text)
        copiedID = record.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedID == record.id { copiedID = nil }
        }
    }
}

// MARK: - Subviews

private struct CategoryChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.orange : Color.secondary.opacity(0.14))
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

private struct IdeaCardRow: View {
    let record: TranscriptRecord
    let isCopied: Bool
    let onCopy: () -> Void
    let onAnalyze: () -> Void

    @State private var showFullText = false

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(record.title ?? "Unbenannte Notiz")
                    .font(.headline)

                if let cat = record.category {
                    Text(cat)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }

                Spacer()

                Text(Self.df.string(from: record.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !record.isAnalyzed {
                    Button("Kategorisieren", action: onAnalyze)
                        .font(.caption)
                        .buttonStyle(.bordered)
                }

                Button(action: onCopy) {
                    Label(isCopied ? "Kopiert" : "Kopieren", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            if let summary = record.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .textSelection(.enabled)
            }

            DisclosureGroup(isExpanded: $showFullText) {
                Text(record.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            } label: {
                Text("Gesprochenen Originaltext anzeigen")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct CalendarReminderRow: View {
    let record: TranscriptRecord
    let reminder: CalendarReminderCandidate
    let calendars: [EKCalendar]
    let defaultCalendarID: String
    let onAddToCalendar: (String, String, String?, Bool, String) -> Void

    @State private var title: String
    @State private var isoDate: String
    @State private var timeString: String
    @State private var isAllDay: Bool
    @State private var selectedCalendarID: String
    @State private var showTranscript = false

    init(
        record: TranscriptRecord,
        reminder: CalendarReminderCandidate,
        calendars: [EKCalendar],
        defaultCalendarID: String,
        onAddToCalendar: @escaping (String, String, String?, Bool, String) -> Void
    ) {
        self.record = record
        self.reminder = reminder
        self.calendars = calendars
        self.defaultCalendarID = defaultCalendarID
        self.onAddToCalendar = onAddToCalendar
        _title = State(initialValue: reminder.title)
        _isoDate = State(initialValue: reminder.isoDate)
        _timeString = State(initialValue: reminder.timeString ?? "09:00")
        _isAllDay = State(initialValue: reminder.isAllDay)
        _selectedCalendarID = State(initialValue: defaultCalendarID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text(formattedGermanDate(isoDate))
                    .font(.caption.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)

                TextField("Termintitel", text: $title)
                    .textFieldStyle(.roundedBorder)

                Toggle("Ganztägig", isOn: $isAllDay)
                    .toggleStyle(.checkbox)

                if !isAllDay {
                    TextField("HH:mm", text: $timeString)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                }
            }

            HStack(spacing: 8) {
                Text("„\(reminder.spokenExcerpt)“")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .italic()
                Spacer()
            }

            HStack(spacing: 10) {
                if calendars.isEmpty {
                    Text("Keine schreibbaren Kalender gefunden")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Zielkalender:", selection: $selectedCalendarID) {
                        ForEach(calendars, id: \.calendarIdentifier) { cal in
                            Text(cal.title).tag(cal.calendarIdentifier)
                        }
                    }
                    .frame(maxWidth: 260)
                }

                Spacer()

                if let addedCal = reminder.addedToCalendarName {
                    Label("In „\(addedCal)“ eingetragen", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }

                Button {
                    let calID = selectedCalendarID.isEmpty ? (calendars.first?.calendarIdentifier ?? "") : selectedCalendarID
                    onAddToCalendar(title, isoDate, isAllDay ? nil : timeString, isAllDay, calID)
                } label: {
                    Label(
                        reminder.addedToCalendarName == nil ? "In Kalender eintragen" : "Erneut eintragen",
                        systemImage: "calendar.badge.plus"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(calendars.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            DisclosureGroup(isExpanded: $showTranscript) {
                Text(record.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            } label: {
                Text("Gesamte Sprachnotiz zu diesem Datum anzeigen")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .onChange(of: defaultCalendarID) { _, newVal in
            if selectedCalendarID.isEmpty {
                selectedCalendarID = newVal
            }
        }
    }

    private func formattedGermanDate(_ iso: String) -> String {
        let inF = DateFormatter()
        inF.locale = Locale(identifier: "en_US_POSIX")
        inF.dateFormat = "yyyy-MM-dd"
        guard let date = inF.date(from: iso) else { return iso }
        let outF = DateFormatter()
        outF.locale = Locale(identifier: "de_DE")
        outF.dateStyle = .medium
        outF.timeStyle = .none
        return outF.string(from: date)
    }
}

private struct RecordRowView: View {
    let record: TranscriptRecord
    let isCopied: Bool
    let people: [PersonCard]
    let onCopy: () -> Void
    let onToggleSave: () -> Void
    let onAnalyze: () -> Void
    let onUpdateText: (String) -> Void
    let onAssignToPerson: (UUID) -> Void
    let onDelete: () -> Void

    @State private var isEditing = false
    @State private var draftText = ""

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(Self.dateFormatter.string(from: record.createdAt))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if let category = record.category {
                    Text(category)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                        .foregroundStyle(.blue)
                }

                if record.savedExplicitly {
                    Label("Gespeichert", systemImage: "opticaldiscdrive.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                } else {
                    Text("Auto")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Text("\(record.model) · \(String(format: "%.1fs", record.durationSeconds))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                if !record.isAnalyzed {
                    Button(action: onAnalyze) {
                        Image(systemName: "sparkles")
                    }
                    .buttonStyle(.borderless)
                    .help("Jetzt lokal kategorisieren & zusammenfassen")
                }

                if !record.savedExplicitly {
                    Button(action: onToggleSave) {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderless)
                    .help("Als gespeichert markieren")
                }

                Button {
                    draftText = record.text
                    isEditing.toggle()
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("Text korrigieren (lernt automatisch ins Wörterbuch)")

                if !people.isEmpty {
                    Menu {
                        ForEach(people) { person in
                            Button("An \(person.displayTitle) anhängen") {
                                onAssignToPerson(person.id)
                            }
                        }
                    } label: {
                        Image(systemName: "person.badge.plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Notiz einer Person zuordnen")
                }

                Button(action: onCopy) {
                    Label(isCopied ? "Kopiert" : "Kopieren", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Eintrag löschen")
            }

            if let title = record.title, !title.isEmpty {
                Text(title)
                    .font(.headline)
            }

            if let summary = record.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $draftText)
                        .font(.body)
                        .frame(minHeight: 70)
                        .padding(4)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    HStack {
                        Text("Geänderte Wörter werden automatisch ins Jargon-Wörterbuch gelernt.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Abbrechen") { isEditing = false }
                        Button("Sichern & Lernen") {
                            isEditing = false
                            onUpdateText(draftText)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                }
            } else {
                Text(record.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !record.attachments.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(record.attachments.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let firstImagePath = record.attachmentPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                        Button("Bild kopieren") {
                            let url = URL(fileURLWithPath: firstImagePath)
                            _ = ClipboardManager.copyImageFile(url)
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
}
