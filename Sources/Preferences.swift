import AppKit

enum InterfaceAccent: String, CaseIterable {
    case mint, blue, violet, amber, coral, graphite

    var labelKey: String { "accent-\(rawValue)" }

    private var colors: (dark: NSColor, light: NSColor) {
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
        switch self {
        case .mint: return (rgb(0.62, 0.94, 0.78), rgb(0.08, 0.36, 0.26))
        case .blue: return (rgb(0.60, 0.82, 1.00), rgb(0.10, 0.34, 0.59))
        case .violet: return (rgb(0.79, 0.72, 1.00), rgb(0.35, 0.23, 0.58))
        case .amber: return (rgb(1.00, 0.81, 0.49), rgb(0.50, 0.31, 0.08))
        case .coral: return (rgb(1.00, 0.71, 0.68), rgb(0.55, 0.23, 0.24))
        case .graphite: return (rgb(0.81, 0.86, 0.89), rgb(0.29, 0.34, 0.39))
        }
    }

    var color: NSColor { Self.palette[self]! }
    func resolvedColor(dark: Bool) -> NSColor { dark ? colors.dark : colors.light }

    private static let palette = Dictionary(uniqueKeysWithValues: allCases.map { accent in
        let colors = accent.colors
        let color = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? colors.dark : colors.light
        }
        return (accent, color)
    })
}

struct ScheduleRevision: Decodable {
    let startMinute: Int
    let endMinute: Int
    let timeZone: String
    let effectiveAt: Double
    var schedule: NightSchedule { NightSchedule(startMinute: startMinute, endMinute: endMinute, timeZone: timeZone) }
}

enum AppPreferences {
    static var previewLanguage: String?
    static var previewTheme: String?
    static var previewAccent: InterfaceAccent?
    static var previewSetupCompleted: Bool?
    static var previewAccess: Bool?
    static var setupCompleted: Bool { previewSetupCompleted ?? UserDefaults.standard.bool(forKey: "setupCompleted") }
    static let changed = Notification.Name("local.nightlock.preferences.changed")
    static let languages: [(String, String)] = [
        ("ru", "Русский"), ("en", "English"), ("zh", "中文"), ("hi", "हिन्दी"),
        ("es", "Español"), ("ar", "العربية"), ("fr", "Français"), ("bn", "বাংলা"),
        ("pt", "Português"), ("id", "Bahasa Indonesia"), ("ur", "اردو")
    ]
    static var language: String { previewLanguage ?? UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "ru" }
    static var theme: String { previewTheme ?? UserDefaults.standard.string(forKey: "interfaceTheme") ?? "system" }
    static var accent: InterfaceAccent {
        if let previewAccent { return previewAccent }
        return UserDefaults.standard.string(forKey: "interfaceAccent").flatMap(InterfaceAccent.init(rawValue:)) ?? .mint
    }
    static var shieldAnimation: ShieldAnimation {
        UserDefaults.standard.string(forKey: "shieldAnimation").flatMap(ShieldAnimation.init(rawValue:)) ?? .tunnel
    }
    static func saveShieldAnimation(_ animation: ShieldAnimation) {
        UserDefaults.standard.set(animation.rawValue, forKey: "shieldAnimation")
    }
    static var isRTL: Bool { ["ar", "ur"].contains(language) }
    static func broadcast() {
        UserDefaults.standard.synchronize()
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }
    static func applyAppearance() {
        switch theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

enum L10n {
    static let catalog: [String: [String: String]] = {
        guard let url = Bundle.main.url(forResource: "Localizations", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { return [:] }
        return values
    }()
    static func text(_ key: String, _ value: String? = nil) -> String {
        let template = catalog[AppPreferences.language]?[key] ?? catalog["en"]?[key] ?? key
        return value.map { template.replacingOccurrences(of: "%1", with: $0) } ?? template
    }
    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    static func schedule(_ value: NightSchedule) -> String {
        let zone = value.timeZone == "Etc/GMT-3" ? "UTC+03:00" : value.timeZone
        let range = "\(clock(value.startMinute))–\(clock(value.endMinute)) · \(zone)"
        return AppPreferences.isRTL ? "\u{2066}" + range + "\u{2069}" : range
    }
    static func date(_ date: Date, zone: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: AppPreferences.language)
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}
