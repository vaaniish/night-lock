import Foundation

struct NightSchedule: Codable {
    let startMinute: Int
    let endMinute: Int
    let timeZone: String

    func validate() throws {
        guard (0..<1440).contains(startMinute), (0..<1440).contains(endMinute),
              startMinute != endMinute, TimeZone(identifier: timeZone) != nil else {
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
        guard let zone = TimeZone(identifier: timeZone) else { return false }
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return false }
        return contains(minute: hour * 60 + minute)
    }
}

enum ScheduleError: Error {
    case invalidConfiguration
}
