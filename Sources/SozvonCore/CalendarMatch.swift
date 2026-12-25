// Calendar event for a recording: its title, attendees and project fill the "What was the call about?" form.
// Pure matching; the app reads the events with EventKit (CalendarPrefill.swift).

import Foundation

public struct CalendarEvent: Equatable, Sendable {
    public struct Attendee: Equatable, Sendable {
        public var name: String
        public var email: String
        public var isMe: Bool
        public init(name: String, email: String = "", isMe: Bool = false) {
            self.name = name
            self.email = email
            self.isMe = isMe
        }
    }

    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var attendees: [Attendee]
    /// A Zoom, Meet, Teams or Telemost link in the URL, location or notes.
    public var hasCallLink: Bool

    public init(title: String, start: Date, end: Date, isAllDay: Bool = false, attendees: [Attendee] = [],
                hasCallLink: Bool = false) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.attendees = attendees
        self.hasCallLink = hasCallLink
    }
}

public enum CalendarMatch {
    /// A recording may start this early before the meeting or this late after its end.
    public static let slack: TimeInterval = 15 * 60
    public static let callHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                                   "telemost.yandex", "whereby.com", "webex.com", "jitsi", "meet.jit.si", "skype.com"]

    public static func hasCallLink(_ texts: [String]) -> Bool {
        texts.contains { t in callHosts.contains { t.localizedCaseInsensitiveContains($0) } }
    }

    /// The event the recording most likely belongs to: not all-day, overlapping the recording start (with
    /// slack), preferring a call link, then attendees, then the start closest to the recording start.
    public static func best(_ events: [CalendarEvent], recordingStart t: Date) -> CalendarEvent? {
        let candidates = events.filter {
            !$0.isAllDay && $0.start.addingTimeInterval(-slack) <= t && t <= $0.end.addingTimeInterval(slack)
                && $0.end.timeIntervalSince($0.start) <= 8 * 3600
        }
        return candidates.min { a, b in
            func rank(_ e: CalendarEvent) -> (Int, Int, Double) {
                (e.hasCallLink ? 0 : 1, e.attendees.contains { !$0.isMe } ? 0 : 1, abs(e.start.timeIntervalSince(t)))
            }
            return rank(a) < rank(b)
        }
    }
}
