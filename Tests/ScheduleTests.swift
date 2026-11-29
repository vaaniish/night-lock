import Foundation

@main
struct ScheduleTests {
    static func main() throws {
        let night = NightSchedule(startMinute: 23 * 60, endMinute: 8 * 60,
                                  timeZone: "Europe/Moscow")
        try night.validate()

        // Check every minute of a day, including both sides of midnight.
        for minute in 0..<1440 {
            let expected = minute < 480 || minute >= 1380
            precondition(night.contains(minute: minute) == expected)
        }

        let parser = ISO8601DateFormatter()
        func date(_ value: String) -> Date { parser.date(from: value)! }
        let cases: [(String, Bool)] = [
            ("2026-11-18T19:59:59Z", false),
            ("2026-11-18T20:00:00Z", true),
            ("2026-11-18T21:00:00Z", true),
            ("2026-11-19T04:59:59Z", true),
            ("2026-11-19T05:00:00Z", false)
        ]
        for (value, expected) in cases {
            precondition(night.isBlocked(at: date(value)) == expected)
        }

        let automatic = NightSchedule(startMinute: night.startMinute, endMinute: night.endMinute, timeZone: "auto")
        do {
            try automatic.validate()
        } catch {
            preconditionFailure("Automatic time zones must be accepted")
        }
        let originalZone = ProcessInfo.processInfo.environment["TZ"]
        defer {
            if let originalZone { setenv("TZ", originalZone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        let automaticCheck = date("2026-11-19T07:15:00Z")
        setenv("TZ", "America/Los_Angeles", 1)
        NSTimeZone.resetSystemTimeZone()
        precondition(automatic.isBlocked(at: automaticCheck), "23:15 in Los Angeles is inside the block")
        setenv("TZ", "Asia/Tokyo", 1)
        NSTimeZone.resetSystemTimeZone()
        precondition(!automatic.isBlocked(at: automaticCheck), "16:15 in Tokyo is outside the block")
        precondition(night.isBlocked(at: date("2026-11-18T20:00:00Z")), "Manual schedules must keep their zone")

        let now = date("2026-11-18T20:05:00Z")
        let deadline = now.addingTimeInterval(15 * 60)
        precondition(!night.isBlocked(at: now, allowedUntil: deadline))
        precondition(!night.isBlocked(at: deadline.addingTimeInterval(-0.001),
                                     allowedUntil: deadline))
        precondition(night.isBlocked(at: deadline, allowedUntil: deadline))
        precondition(night.isBlocked(at: deadline.addingTimeInterval(1),
                                    allowedUntil: deadline))

        let daytime = NightSchedule(startMinute: 9 * 60, endMinute: 17 * 60,
                                    timeZone: "Europe/Moscow")
        try daytime.validate()
        precondition(!daytime.contains(minute: 539))
        precondition(daytime.contains(minute: 540))
        precondition(daytime.contains(minute: 1019))
        precondition(!daytime.contains(minute: 1020))

        let skippedStart = NightSchedule(startMinute: 150, endMinute: 255, timeZone: "America/New_York")
        precondition(!skippedStart.isBlocked(at: date("2026-03-08T07:29:59Z")))
        precondition(skippedStart.isBlocked(at: date("2026-03-08T07:30:00Z")))
        let repeatedEnd = NightSchedule(startMinute: 30, endMinute: 90, timeZone: "America/New_York")
        precondition(repeatedEnd.isBlocked(at: date("2026-11-01T05:29:59Z")))
        precondition(!repeatedEnd.isBlocked(at: date("2026-11-01T06:15:00Z")))

        for invalid in [
            NightSchedule(startMinute: -1, endMinute: 480, timeZone: "Europe/Moscow"),
            NightSchedule(startMinute: 1380, endMinute: 1440, timeZone: "Europe/Moscow"),
            NightSchedule(startMinute: 480, endMinute: 480, timeZone: "Europe/Moscow"),
            NightSchedule(startMinute: 1380, endMinute: 480, timeZone: "Invalid/Zone")
        ] {
            var rejected = false
            do { try invalid.validate() } catch { rejected = true }
            precondition(rejected)
        }
        print("PASS: overnight schedule, automatic and manual time zones, boundaries, temporary overrides, invalid settings")
    }
}
