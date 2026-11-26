@preconcurrency import EventKit
import Foundation

enum CalendarManagerError: LocalizedError {
    case accessDenied
    case calendarNotFound
    case invalidDate(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Kalender-Zugriff verweigert. Bitte unter Systemeinstellungen → Datenschutz & Sicherheit → Kalender für SpeakEasy erlauben."
        case .calendarNotFound:
            return "Ausgewählter Kalender wurde nicht gefunden."
        case .invalidDate(let raw):
            return "Ungültiges Datumsformat: \(raw)"
        }
    }
}

@MainActor
final class CalendarManager: ObservableObject {
    @Published private(set) var calendars: [EKCalendar] = []
    @Published private(set) var hasAccess = false
    @Published var defaultCalendarIdentifier: String = ""

    private let eventStore = EKEventStore()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    init() {
        updateStatusOnly()
    }

    func updateStatusOnly() {
        let status = EKEventStore.authorizationStatus(for: .event)
        hasAccess = (status == .fullAccess)
        if hasAccess {
            reloadCalendars()
        }
    }

    func requestAccessAndLoad() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess {
            hasAccess = true
            reloadCalendars()
            return true
        }
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            hasAccess = granted
            if granted {
                reloadCalendars()
            }
            return granted
        } catch {
            hasAccess = false
            return false
        }
    }

    func reloadCalendars() {
        let writable = eventStore.calendars(for: .event)
            .filter { $0.allowsContentModifications }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        calendars = writable
        if defaultCalendarIdentifier.isEmpty || !writable.contains(where: { $0.calendarIdentifier == defaultCalendarIdentifier }) {
            defaultCalendarIdentifier = eventStore.defaultCalendarForNewEvents?.calendarIdentifier
                ?? writable.first?.calendarIdentifier
                ?? ""
        }
    }

    func createEvent(
        title: String,
        isoDate: String,
        timeString: String?,
        isAllDay: Bool,
        notes: String,
        calendarIdentifier: String
    ) async throws -> (eventID: String, calendarTitle: String) {
        let granted = await requestAccessAndLoad()
        guard granted else {
            throw CalendarManagerError.accessDenied
        }

        guard let targetCalendar = calendars.first(where: { $0.calendarIdentifier == calendarIdentifier })
            ?? eventStore.defaultCalendarForNewEvents
            ?? calendars.first else {
            throw CalendarManagerError.calendarNotFound
        }

        let event = EKEvent(eventStore: eventStore)
        event.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.notes = notes
        event.calendar = targetCalendar

        if isAllDay || timeString == nil {
            guard let dayDate = Self.dateFormatter.date(from: isoDate) else {
                throw CalendarManagerError.invalidDate(isoDate)
            }
            event.isAllDay = true
            event.startDate = dayDate
            event.endDate = dayDate
        } else {
            let combined = "\(isoDate) \(timeString ?? "09:00")"
            guard let start = Self.dateTimeFormatter.date(from: combined) else {
                throw CalendarManagerError.invalidDate(combined)
            }
            event.isAllDay = false
            event.startDate = start
            event.endDate = start.addingTimeInterval(3600)
            event.addAlarm(EKAlarm(relativeOffset: -15 * 60))
        }

        try eventStore.save(event, span: .thisEvent, commit: true)
        return (event.eventIdentifier ?? UUID().uuidString, targetCalendar.title)
    }
}
