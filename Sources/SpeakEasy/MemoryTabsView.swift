import AppKit
import SwiftUI

// MARK: - Tab: Personen-Kartei (Offizieller Name + Spitzname, Geburtstag, Vorlieben, Wer wen kennt, Texte)

struct PersonenTabView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var memoryStore: PersonalMemoryStore

    @State private var searchQuery = ""
    @State private var selectedPersonID: UUID?
    @State private var showNewPersonForm = false

    @State private var newOfficialName = ""
    @State private var newNicknames = ""
    @State private var newRelationship = "Freundeskreis"
    @State private var newBirthday = ""

    private var filteredPeople: [PersonCard] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return memoryStore.people }
        return memoryStore.people.filter { p in
            p.officialName.localizedCaseInsensitiveContains(q)
                || p.nicknames.joined(separator: " ").localizedCaseInsensitiveContains(q)
                || p.relationshipCategory.localizedCaseInsensitiveContains(q)
                || (p.birthday?.localizedCaseInsensitiveContains(q) ?? false)
                || p.likesAndHighlights.joined(separator: " ").localizedCaseInsensitiveContains(q)
                || p.factsAndNotes.joined(separator: " ").localizedCaseInsensitiveContains(q)
                || p.knownConnections.joined(separator: " ").localizedCaseInsensitiveContains(q)
                || p.interactions.map(\.rawText).joined(separator: " ").localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Person, Spitzname, Ort (z. B. Alex, Boulderhalle)…", text: $searchQuery)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

                Button {
                    showNewPersonForm.toggle()
                } label: {
                    Label("Neue Person", systemImage: "person.badge.plus")
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([memoryStore.peopleDirectoryURL])
                } label: {
                    Label("Personen-Ordner", systemImage: "folder")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if showNewPersonForm {
                Divider()
                HStack(spacing: 8) {
                    TextField("Offizieller Name (z. B. Alexander)", text: $newOfficialName)
                    TextField("Spitznamen (z. B. Alex)", text: $newNicknames)
                    TextField("Kreis (z. B. Freundeskreis)", text: $newRelationship)
                        .frame(width: 140)
                    TextField("Geburtstag (optional)", text: $newBirthday)
                        .frame(width: 120)
                    Button("Anlegen") {
                        memoryStore.createPersonCard(
                            officialName: newOfficialName,
                            nicknames: newNicknames.split(separator: ",").map(String.init),
                            relationship: newRelationship,
                            birthday: newBirthday
                        )
                        newOfficialName = ""
                        newNicknames = ""
                        newBirthday = ""
                        showNewPersonForm = false
                        selectedPersonID = memoryStore.people.first?.id
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(newOfficialName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.06))
            }

            Divider()

            if filteredPeople.isEmpty {
                ContentUnavailableView(
                    memoryStore.people.isEmpty ? "Noch keine Personen erfasst" : "Keine Person gefunden",
                    systemImage: "person.2",
                    description: Text("Sobald du jemanden erwähnst (z. B. „Alexander, den alle Alex nennen…“), legt Gemma automatisch eine Karteikarte an – oder füge oben manuell eine hinzu.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(filteredPeople, selection: $selectedPersonID) { person in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(person.officialName)
                                    .font(.headline)
                                if !person.nicknames.isEmpty {
                                    Text("„\(person.nicknames.joined(separator: ", "))“")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(person.relationshipCategory)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.blue)
                                if let bday = person.birthday, !bday.isEmpty {
                                    Text("🎂 \(bday)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(person.lastMentionedAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(person.id)
                    }
                    .frame(minWidth: 250, idealWidth: 290, maxWidth: 340)

                    if let activeID = selectedPersonID ?? filteredPeople.first?.id,
                       let activePerson = memoryStore.people.first(where: { $0.id == activeID }) {
                        PersonCardDetailView(controller: controller, memoryStore: memoryStore, person: activePerson)
                    }
                }
            }
        }
    }
}

private struct PersonCardDetailView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var memoryStore: PersonalMemoryStore
    let person: PersonCard

    @State private var editName = ""
    @State private var editNicknames = ""
    @State private var editRelationship = ""
    @State private var editBirthday = ""
    @State private var newLikeText = ""
    @State private var newFactText = ""
    @State private var newConnectionText = ""
    @State private var directMessageText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(person.displayTitle)
                            .font(.title2.bold())
                        Text("Zuletzt erwähnt: \(person.lastMentionedAt.formatted(date: .abbreviated, time: .shortened)) · \(person.interactions.count) Einträge")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        memoryStore.deletePerson(id: person.id)
                    } label: {
                        Label("Karte löschen", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }

                // Editable core identity fields
                GroupBox("Stammdaten (Offiziell & Spitzname)") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Text("Offiziell:").font(.caption).foregroundStyle(.secondary)
                            TextField("Offizieller Name", text: $editName)
                            Text("Spitznamen:").font(.caption).foregroundStyle(.secondary)
                            TextField("Alex, …", text: $editNicknames)
                        }
                        GridRow {
                            Text("Kreis:").font(.caption).foregroundStyle(.secondary)
                            TextField("Freundeskreis / Uni / Arbeit", text: $editRelationship)
                            Text("Geburtstag:").font(.caption).foregroundStyle(.secondary)
                            TextField("z. B. 14.05.", text: $editBirthday)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button("Stammdaten sichern") {
                            saveMetadata()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                    .padding(.top, 6)
                }

                // Likes, Facts & Connections
                GroupBox("Was er/sie geil fand & Vorlieben") {
                    editableTagSection(items: person.likesAndHighlights, placeholder: "Vorliebe hinzufügen…", input: $newLikeText) { added in
                        memoryStore.updatePersonMetadata(
                            personID: person.id,
                            officialName: editName,
                            nicknamesCSV: editNicknames,
                            relationship: editRelationship,
                            birthday: editBirthday,
                            likes: person.likesAndHighlights + [added],
                            facts: person.factsAndNotes,
                            connections: person.knownConnections
                        )
                    }
                }

                GroupBox("Fakten, Notizen & Erinnerungen") {
                    editableTagSection(items: person.factsAndNotes, placeholder: "Fakt / Erinnerung hinzufügen…", input: $newFactText) { added in
                        memoryStore.updatePersonMetadata(
                            personID: person.id,
                            officialName: editName,
                            nicknamesCSV: editNicknames,
                            relationship: editRelationship,
                            birthday: editBirthday,
                            likes: person.likesAndHighlights,
                            facts: person.factsAndNotes + [added],
                            connections: person.knownConnections
                        )
                    }
                }

                GroupBox("Wer wen kennt & Verbindungen") {
                    editableTagSection(items: person.knownConnections, placeholder: "Verbindung (z. B. kennt Lisa aus dem Studium)…", input: $newConnectionText) { added in
                        memoryStore.updatePersonMetadata(
                            personID: person.id,
                            officialName: editName,
                            nicknamesCSV: editNicknames,
                            relationship: editRelationship,
                            birthday: editBirthday,
                            likes: person.likesAndHighlights,
                            facts: person.factsAndNotes,
                            connections: person.knownConnections + [added]
                        )
                    }
                }

                // Save pasted/written text message to/about this person
                GroupBox("Geschriebenen Text / Nachricht zu \(person.officialName) speichern") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $directMessageText)
                            .font(.body)
                            .frame(minHeight: 64, maxHeight: 110)
                            .padding(4)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

                        HStack {
                            Text("Wird in der Kartei abgelegt & auf Wunsch lokal mit Gemma ausgewertet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Text speichern & auswerten") {
                                let msg = directMessageText
                                directMessageText = ""
                                Task {
                                    await controller.saveTextMessageForPerson(personID: person.id, text: msg)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .disabled(directMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }

                // Chronological log
                GroupBox("Gespeicherte Erwähnungen & Nachrichten (\(person.interactions.count))") {
                    if person.interactions.isEmpty {
                        Text("Noch keine Gespräche oder Texte hinterlegt.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(person.interactions) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(entry.source)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.15), in: Capsule())
                                            .foregroundStyle(.orange)
                                    }
                                    Text(entry.rawText)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .onAppear(perform: syncDraft)
        .onChange(of: person.id) { _, _ in syncDraft() }
    }

    private func syncDraft() {
        editName = person.officialName
        editNicknames = person.nicknames.joined(separator: ", ")
        editRelationship = person.relationshipCategory
        editBirthday = person.birthday ?? ""
    }

    private func saveMetadata() {
        memoryStore.updatePersonMetadata(
            personID: person.id,
            officialName: editName,
            nicknamesCSV: editNicknames,
            relationship: editRelationship,
            birthday: editBirthday,
            likes: person.likesAndHighlights,
            facts: person.factsAndNotes,
            connections: person.knownConnections
        )
    }

    private func editableTagSection(
        items: [String],
        placeholder: String,
        input: Binding<String>,
        onAdd: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                Text("Noch keine Einträge")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items, id: \.self) { item in
                    Text("• \(item)")
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
            HStack {
                TextField(placeholder, text: input)
                    .textFieldStyle(.roundedBorder)
                Button("Hinzufügen") {
                    let clean = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    input.wrappedValue = ""
                    onAdd(clean)
                }
                .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

// MARK: - Tab: Meetings & Vorlesungen (inkl. 30-Tage Monats-Zusammenfassung)

struct SessionsTabView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var memoryStore: PersonalMemoryStore

    @State private var filter: SessionFilter = .all
    @State private var expandedRawIDs: Set<UUID> = []

    enum SessionFilter: String, CaseIterable {
        case all = "Alle"
        case labor = "Labor"
        case vorlesung = "Vorlesungen"
        case meeting = "Meetings"
        case condensed = "Monats-Archiv (30+ Tage)"
    }

    private var filteredSessions: [StudyOrMeetingSession] {
        memoryStore.sessions.filter { s in
            switch filter {
            case .all: return true
            case .labor: return s.kind == .labor
            case .vorlesung: return s.kind == .vorlesung
            case .meeting: return s.kind == .meeting
            case .condensed: return s.isMonthlyCondensed
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Filter", selection: $filter) {
                    ForEach(SessionFilter.allCases, id: \.self) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)

                Spacer()

                Button {
                    Task { await controller.condenseUnusedSessionsIfNeeded() }
                } label: {
                    Label("30-Tage-Check", systemImage: "calendar.badge.clock")
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([memoryStore.sessionsDirectoryURL])
                } label: {
                    Label("Sitzungen-Ordner", systemImage: "folder")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filteredSessions.isEmpty {
                ContentUnavailableView(
                    "Noch keine Vorlesungen oder Meetings",
                    systemImage: "graduationcap",
                    description: Text("Wenn du ein Meeting oder eine Vorlesung aufnimmst (oder vom iPhone importierst), erkennt Gemma das Thema automatisch und fasst ungenutzte Sitzungen nach 1 Monat kompakt zusammen – der Originaltext bleibt immer erhalten.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredSessions) { session in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(session.kind.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (session.kind == .labor ? Color.orange : (session.kind == .vorlesung ? Color.purple : Color.teal)).opacity(0.16),
                                    in: Capsule()
                                )
                                .foregroundStyle(session.kind == .labor ? .orange : (session.kind == .vorlesung ? .purple : .teal))

                            if session.isMonthlyCondensed {
                                Label("Monats-Zusammenfassung", systemImage: "archivebox.fill")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.orange)
                            }

                            Text(session.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("· Zuletzt genutzt: \(session.lastAccessedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Spacer()

                            Button("Als genutzt markieren") {
                                memoryStore.markSessionAccessed(id: session.id)
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)

                            if !session.isMonthlyCondensed {
                                Button("Jetzt zusammenfassen") {
                                    Task { await controller.condenseSessionNow(id: session.id) }
                                }
                                .font(.caption)
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                            }
                        }

                        Text(session.title)
                            .font(.headline)

                        Text(session.summary)
                            .font(.callout)
                            .textSelection(.enabled)

                        if !session.keyPoints.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Wichtigste Punkte:")
                                    .font(.caption.weight(.semibold))
                                ForEach(session.keyPoints, id: \.self) { kp in
                                    Text("• \(kp)")
                                        .font(.caption)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.top, 2)
                        }

                        if !session.actionItems.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Aufgaben / To-Dos:")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                ForEach(session.actionItems, id: \.self) { item in
                                    Text("☐ \(item)")
                                        .font(.caption)
                                        .textSelection(.enabled)
                                }
                            }
                        }

                        HStack {
                            Button(expandedRawIDs.contains(session.id) ? "Originaltext ausblenden" : "Originaltext anzeigen (erhalten)") {
                                if expandedRawIDs.contains(session.id) {
                                    expandedRawIDs.remove(session.id)
                                } else {
                                    expandedRawIDs.insert(session.id)
                                    memoryStore.markSessionAccessed(id: session.id)
                                }
                            }
                            .font(.caption)
                            .buttonStyle(.link)

                            if let mdPath = session.markdownFilePath {
                                Button("Markdown öffnen") {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: mdPath))
                                }
                                .font(.caption)
                                .buttonStyle(.link)
                            }
                        }

                        if expandedRawIDs.contains(session.id) {
                            Text(session.rawTranscript)
                                .font(.caption)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
            }
        }
    }
}

// MARK: - Tab: Persönliches Wörterbuch & Jargon

struct VocabularyTabView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var memoryStore: PersonalMemoryStore

    @State private var termInput = ""
    @State private var aliasInput = ""
    @State private var categoryInput = "Jargon"
    @State private var notesInput = ""

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Mein Jargon & persönliches Wörterbuch")
                    .font(.headline)
                Text("Gemma nutzt diese Begriffe direkt beim Transkribieren & Kategorisieren. Wenn du Wörter im Verlauf korrigierst, lernt SpeakEasy neue Schreibweisen automatisch dazu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    TextField("Richtiges Wort (z. B. Boulderhalle)", text: $termInput)
                    TextField("Falsch erkannt als (optional, z. B. Bolderhalle)", text: $aliasInput)
                    TextField("Kategorie", text: $categoryInput)
                        .frame(width: 110)
                    TextField("Bedeutung / Notiz", text: $notesInput)
                    Button("Lernen") {
                        let aliases = aliasInput.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        memoryStore.upsertVocabularyTerm(
                            term: termInput,
                            aliases: aliases,
                            category: categoryInput,
                            notes: notesInput,
                            isPinned: true
                        )
                        termInput = ""
                        aliasInput = ""
                        notesInput = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(termInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .textFieldStyle(.roundedBorder)
            }
            .padding(16)
            .background(Color.orange.opacity(0.06))

            Divider()

            if memoryStore.vocabulary.isEmpty {
                ContentUnavailableView(
                    "Wörterbuch wächst beim Diktieren",
                    systemImage: "character.book.closed",
                    description: Text("Sobald du diktierst oder Begriffe ergänzt, merkt sich SpeakEasy deinen Slang, Orte, Fachbegriffe und Namen.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(memoryStore.vocabulary) { entry in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if entry.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                Text(entry.term)
                                    .font(.headline)
                                Text(entry.category)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                Text("\(entry.usageCount)×")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if !entry.aliases.isEmpty {
                                Text("Korrigiert automatisch: \(entry.aliases.joined(separator: ", ")) → \(entry.term)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            if !entry.notes.isEmpty {
                                Text(entry.notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            memoryStore.deleteVocabularyEntry(id: entry.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
    }
}
