import AppKit

enum InterfaceAccent: String, CaseIterable {
    case mint, blue, violet, amber, coral, graphite
    case butter, sage, aqua, periwinkle, rose, almond

    var labelKey: String { "accent-\(rawValue)" }

    var color: NSColor { Self.palette[self]! }
    private static let palette: [InterfaceAccent: NSColor] = [
        .mint: NSColor(srgbRed: 0.62, green: 0.94, blue: 0.78, alpha: 1),
        .blue: NSColor(srgbRed: 0.60, green: 0.82, blue: 1, alpha: 1),
        .violet: NSColor(srgbRed: 0.79, green: 0.72, blue: 1, alpha: 1),
        .amber: NSColor(srgbRed: 1, green: 0.81, blue: 0.49, alpha: 1),
        .coral: NSColor(srgbRed: 1, green: 0.71, blue: 0.68, alpha: 1),
        .graphite: NSColor(srgbRed: 0.81, green: 0.86, blue: 0.89, alpha: 1),
        .butter: NSColor(srgbRed: 0.99, green: 0.90, blue: 0.65, alpha: 1),
        .sage: NSColor(srgbRed: 0.79, green: 0.86, blue: 0.65, alpha: 1),
        .aqua: NSColor(srgbRed: 0.53, green: 0.90, blue: 0.88, alpha: 1),
        .periwinkle: NSColor(srgbRed: 0.67, green: 0.70, blue: 0.99, alpha: 1),
        .rose: NSColor(srgbRed: 0.97, green: 0.70, blue: 0.81, alpha: 1),
        .almond: NSColor(srgbRed: 0.90, green: 0.80, blue: 0.72, alpha: 1)
    ]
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
    static var previewAccent: InterfaceAccent?
    static var previewAnimation: ShieldAnimation?
    static var previewSetupCompleted: Bool?
    static var previewAccess: Bool?
    static var setupCompleted: Bool { previewSetupCompleted ?? UserDefaults.standard.bool(forKey: "setupCompleted") }
    static var keepServiceOnQuit: Bool {
        get { !UserDefaults.standard.bool(forKey: "stopServiceOnQuit") }
        set { UserDefaults.standard.set(!newValue, forKey: "stopServiceOnQuit") }
    }
    static let changed = Notification.Name("local.nightlock.preferences.changed")
    static let languages: [(String, String)] = [
        ("ru", "Русский"), ("en", "English"), ("zh", "中文"), ("hi", "हिन्दी"),
        ("es", "Español"), ("ar", "العربية"), ("fr", "Français"), ("bn", "বাংলা"),
        ("pt", "Português"), ("id", "Bahasa Indonesia"), ("ur", "اردو")
    ]
    static var language: String { previewLanguage ?? UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "ru" }
    static var accent: InterfaceAccent {
        if let previewAccent { return previewAccent }
        return UserDefaults.standard.string(forKey: "interfaceAccent").flatMap(InterfaceAccent.init(rawValue:)) ?? .mint
    }
    static func saveLanguage(_ code: String) {
        #if !NIGHTLOCK_RELEASE
        if previewLanguage != nil { previewLanguage = code; return }
        #endif
        UserDefaults.standard.set(code, forKey: "interfaceLanguage")
        broadcast()
    }
    static func saveAccent(_ accent: InterfaceAccent) {
        #if !NIGHTLOCK_RELEASE
        if previewAccent != nil { previewAccent = accent; return }
        #endif
        UserDefaults.standard.set(accent.rawValue, forKey: "interfaceAccent")
        broadcast()
    }
    static var shieldAnimation: ShieldAnimation {
        previewAnimation ?? UserDefaults.standard.string(forKey: "shieldAnimation")
            .flatMap(ShieldAnimation.init(rawValue:)) ?? .radioWaves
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
        NSApp.appearance = NSAppearance(named: .darkAqua)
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
        let range = "\(clock(value.startMinute))–\(clock(value.endMinute))"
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
