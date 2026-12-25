import EventKit
import Foundation
import SozvonCore

@MainActor
enum CalendarPrefill {
    private static let store = EKEventStore()

    private static var enabled: Bool {
        UserDefaults.standard.object(forKey: "calendarPrefill") as? Bool ?? true
    }

    /// Ask for access if it was never asked. Returns whether events can be read.
    private static func requestAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }

    /// The meeting at the time of a recording, if the calendar may be read (asks for access the first time).
    static func meeting(at date: Date) async -> CalendarEvent? {
        guard enabled, await requestAccess() else { return nil }
        return event(at: date)
    }

    private static func event(at date: Date) -> CalendarEvent? {
        let predicate = store.predicateForEvents(withStart: date.addingTimeInterval(-8 * 3600),
                                                 end: date.addingTimeInterval(3600), calendars: nil)
        let events = store.events(matching: predicate).compactMap { e -> CalendarEvent? in
            guard e.status != .canceled,
                  e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined else { return nil }
            let attendees = (e.attendees ?? []).map { a in
                CalendarEvent.Attendee(name: a.name ?? "", isMe: a.isCurrentUser)
            }
            return CalendarEvent(title: e.title ?? "", start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                                 attendees: attendees,
                                 hasCallLink: CalendarMatch.hasCallLink([e.url?.absoluteString, e.location, e.notes].compactMap { $0 }))
        }
        return CalendarMatch.best(events, recordingStart: date)
    }
}
