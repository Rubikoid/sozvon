import Foundation

public enum CallDays {
    public struct Labels {
        public var today: String
        public var yesterday: String
        public var undated: String
        /// The title of any other day, e.g. "November 5, 2026".
        public var format: (Date) -> String

        public init(today: String, yesterday: String, undated: String, format: @escaping (Date) -> String) {
            self.today = today
            self.yesterday = yesterday
            self.undated = undated
            self.format = format
        }
    }

    /// Groups by day in the order of first appearance: "Today", "Yesterday", the date; no date: its own group.
    public static func group<Entry>(_ calls: [Entry], date: (Entry) -> Date?, now: Date,
                                    calendar: Calendar, labels: Labels) -> [(String, [Entry])] {
        var out: [(String, [Entry])] = []
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        for c in calls {
            let key: String
            if let d = date(c) {
                if calendar.isDate(d, inSameDayAs: now) { key = labels.today }
                else if let yesterday, calendar.isDate(d, inSameDayAs: yesterday) { key = labels.yesterday }
                else { key = labels.format(d) }
            } else {
                key = labels.undated
            }
            if let i = out.firstIndex(where: { $0.0 == key }) { out[i].1.append(c) } else { out.append((key, [c])) }
        }
        return out
    }
}
