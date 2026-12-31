import Foundation

// MARK: - ListDue

/// Due dates as the web stores and shows them: a day has no time zone and never shifts, and a moment is
/// shown in this phone's time.
enum ListDue {

    static func date(_ due: String) -> Date? {
        due.count > 10 ? moment(due) : day.date(from: due)
    }

    static func text(for date: Date, withTime: Bool) -> String {
        withTime ? fractional.string(from: date) : day.string(from: date)
    }

    static func label(_ due: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(due) else { return due }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let label: String
        switch days {
        case 0: label = "Today"
        case 1: label = "Tomorrow"
        case -1: label = "Yesterday"
        default:
            let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            label = date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        }
        return due.count > 10 ? "\(label) \(date.formatted(date: .omitted, time: .shortened))" : label
    }

    static func isOverdue(_ item: ListEntry, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !item.isDone, let date = item.due.flatMap(date) else { return false }
        return calendar.startOfDay(for: date) < calendar.startOfDay(for: now)
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let whole = ISO8601DateFormatter()

    private static func moment(_ text: String) -> Date? { fractional.date(from: text) ?? whole.date(from: text) }
}
