import AppKit
import ApplicationServices

enum PermissionRepair {
    static let resetKey = "accessibilityRepairBuild"

    // A host process's AXIsProcessTrusted() must never suppress repair of NightLock.
    // Repeated requests for this build must preserve a newly granted permission.
    static func shouldReset(build: String, previous: String?, capable: Bool) -> Bool {
        !capable && !build.isEmpty && build != previous
    }

    static func request(repair: Bool) -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let defaults = UserDefaults.standard
        let build = Bundle.main.object(forInfoDictionaryKey: "NightLockBuildID") as? String ?? ""
        // This process was started independently by launchd, matching the real Agent.
        if repair && shouldReset(build: build, previous: defaults.string(forKey: resetKey), capable: KeyboardGate.probe()) {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", "local.nightlock.app"]
            reset.standardOutput = FileHandle.nullDevice; reset.standardError = FileHandle.nullDevice
            do { try reset.run(); reset.waitUntilExit() } catch { return false }
            guard reset.terminationStatus == 0 else { return false }
            defaults.set(build, forKey: resetKey)
            _ = defaults.synchronize()
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            return NSWorkspace.shared.open(url)
        }
        return false
    }
}
