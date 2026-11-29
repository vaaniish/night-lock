import Foundation

struct NightSchedule: Codable, Equatable {
    static let systemTimeZone = "auto"

    let startMinute: Int
    let endMinute: Int
    let timeZone: String

    private var resolvedTimeZone: TimeZone? {
        if timeZone == Self.systemTimeZone { return .autoupdatingCurrent }
        return TimeZone(identifier: timeZone)
    }

    func validate() throws {
        guard (0..<1440).contains(startMinute), (0..<1440).contains(endMinute),
              startMinute != endMinute, resolvedTimeZone != nil else {
            throw ScheduleError.invalidConfiguration
        }
    }

    func contains(minute: Int) -> Bool {
        guard (0..<1440).contains(minute) else { return false }
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }

    func isBlocked(at date: Date, allowedUntil: Date? = nil) -> Bool {
        if let deadline = allowedUntil, date < deadline { return false }
        var calendar = Calendar(identifier: .gregorian)
        guard (0..<1440).contains(startMinute), (0..<1440).contains(endMinute), startMinute != endMinute,
              let zone = resolvedTimeZone else { return false }
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: date)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        func boundary(_ minute: Int, on day: Date) -> Date? {
            if let match = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0,
                                         of: day, matchingPolicy: .strict, repeatedTimePolicy: .first),
               calendar.isDate(match, inSameDayAs: day) { return match }
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = minute / 60
            parts.minute = minute % 60
            parts.second = 0
            return calendar.date(from: parts)
        }
        return [today, yesterday].compactMap { $0 }.contains { day in
            let endDay = endMinute > startMinute ? day : calendar.date(byAdding: .day, value: 1, to: day)
            guard let endDay, let start = boundary(startMinute, on: day),
                  let end = boundary(endMinute, on: endDay) else { return false }
            return start <= date && date < end
        }
    }
}

enum ScheduleError: Error {
    case invalidConfiguration
}
