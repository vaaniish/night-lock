import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

let installPath = "/Library/Application Support/NightLock"
let installedPython = installPath + "/python/bin/python3"
let socketPath = "/var/run/night-lock.sock"

struct Configuration: Decodable {
    let version: Int
    let targetUID: UInt32
    let startMinute: Int
    let endMinute: Int
    let timeZone: String
    let mode: String
    let testUntil: Double
    let generation: String
    var scheduleRevisions: [ScheduleRevision]? = nil
    var scheduleConfigured: Bool? = nil
    var serviceAutoStart: Bool? = nil
    var testSleepEnabled: Bool? = nil
    var testDisplaySchedule: NightSchedule? = nil
    var shieldSchedule: NightSchedule {
        if mode != "production", let value = testDisplaySchedule { return value }
        return displaySchedule
    }
    var displaySchedule: NightSchedule {
        let active = scheduleRevisions?.last { $0.effectiveAt <= Date().timeIntervalSince1970 }
        return active?.schedule ?? schedule
    }
    var pendingSchedule: ScheduleRevision? {
        scheduleRevisions?.first { $0.effectiveAt > Date().timeIntervalSince1970 }
    }
    var schedule: NightSchedule {
        NightSchedule(startMinute: startMinute, endMinute: endMinute, timeZone: timeZone)
    }
}

struct Marker: Decodable {
    let paused: Bool
    let generation: String
    let mode: String
    let testUntil: Double
    var reason: String? = nil
}

struct Reply: Decodable {
    let ok: Bool
    let paused: Bool?
    let blocked: Bool?
    let allowedUntil: Double?
    let extensionAvailable: Bool?
    let paired: Bool?
    let retryAfter: Int?
    let sleepIn: Double?
    let automaticSleep: Bool?
    let sleepPending: Bool?
    let error: String?
    let timeZone: String?
    let periodEnd: Double?
    let inputReady: Bool?
    let testSleepEnabled: Bool?
    let sleepError: Bool?
    let pairingUri: String?
    let pairingExpiresIn: Double?
    let redeemed: Bool?
}

enum LocalError: Error { case configuration, connection, untrustedServer, response }

func secureData(_ path: String) throws -> Data {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
    guard descriptor >= 0 else { throw LocalError.configuration }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == 0,
          (info.st_mode & S_IFMT) == S_IFREG, (info.st_mode & 0o022) == 0,
          info.st_size > 0, info.st_size < 32768 else { throw LocalError.configuration }
    return handle.readDataToEndOfFile()
}

func loadConfiguration() throws -> Configuration {
    let value = try JSONDecoder().decode(Configuration.self, from: secureData(installPath + "/config.json"))
    try value.schedule.validate()
    guard value.version == 2, value.targetUID >= 500,
          ["production", "control", "shield"].contains(value.mode),
          value.mode == "production" || value.testUntil > 0 else { throw LocalError.configuration }
    return value
}

func marker() -> Marker? {
    guard let data = try? secureData(installPath + "/runtime.json") else { return nil }
    return try? JSONDecoder().decode(Marker.self, from: data)
}

func request(_ object: [String: Any]) throws -> Reply {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LocalError.connection }
    defer { close(descriptor) }
    var noSignal: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(socketPath.utf8) + [0]) }
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { throw LocalError.connection }
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(descriptor, &uid, &gid) == 0, uid == 0 else { throw LocalError.untrustedServer }
    var payload = try JSONSerialization.data(withJSONObject: object)
    payload.append(10)
    try payload.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
            guard count > 0 else { throw LocalError.connection }
            offset += count
        }
    }
    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 512)
    while response.count < 4096 {
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { throw LocalError.response }
        response.append(contentsOf: buffer.prefix(count))
        if response.contains(10) { return try JSONDecoder().decode(Reply.self, from: response) }
    }
    throw LocalError.response
}

func sessionUnlocked() -> Bool {
    guard let value = CGSessionCopyCurrentDictionary() as? [String: Any],
          value["kCGSSessionOnConsoleKey"] as? Bool == true else { return false }
    return value["CGSSessionScreenIsLocked"] as? Bool != true
}

final class ShieldWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class SolarPlanetButton: NSButton {
    let planet: ASCIIPlanetaryMotion.Planet

    init(planet: ASCIIPlanetaryMotion.Planet) {
        self.planet = planet
        super.init(frame: .zero)
        let key = "solarPlanet-\(planet.rawValue)"
        identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        title = L10n.text(key)
        isBordered = false
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {}
}

/// The native targets follow the rendered disks. The shield's regular controls
/// take priority in places where the scene passes under them.
private final class SolarPlanetControls: NSView {
    private weak var backdrop: ShieldBackdrop?
    private let canInteract: () -> Bool
    private let reservedViews: [NSView]
    private let targets = ASCIIPlanetaryMotion.Planet.allCases.map(SolarPlanetButton.init(planet:))

    init(backdrop: ShieldBackdrop, reservedViews: [NSView], canInteract: @escaping () -> Bool) {
        self.backdrop = backdrop
        self.reservedViews = reservedViews
        self.canInteract = canInteract
        super.init(frame: backdrop.bounds)
        autoresizingMask = [.width, .height]
        for target in targets {
            target.target = self
            target.action = #selector(toggleFocus(_:))
            target.isHidden = true
            addSubview(target)
        }
        backdrop.onPlanetFrame = { [weak self] placements in self?.refresh(placements) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor, canInteract(), let backdrop else { return nil }
        let p = convert(point, from: superview)
        let occupied = backdrop.protectedControls + reservedViews
        guard !occupied.contains(where: {
            !$0.isHiddenOrHasHiddenAncestor && convert($0.bounds, from: $0).contains(p)
        }) else { return nil }
        var closest: SolarPlanetButton?
        var distance = CGFloat.infinity
        for target in targets where !target.isHidden && target.isEnabled {
            let offset = hypot(p.x - target.frame.midX, p.y - target.frame.midY)
            if offset <= target.frame.width / 2 && offset < distance {
                closest = target
                distance = offset
            }
        }
        return closest
    }

    func refresh(_ placements: [ASCIIPlanetaryMotion.Placement]) {
        guard let backdrop else { return }
        for target in targets {
            guard let place = placements.first(where: { $0.planet == target.planet }) else {
                target.isHidden = true
                continue
            }
            let center = convert(place.center, from: backdrop)
            let radius = max(15, place.radius + 3)
            let frame = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            if target.frame != frame { target.frame = frame }
            target.isHidden = false
            let help = backdrop.focusedPlanet == target.planet ? L10n.text("solarClosePlanet") : nil
            if target.accessibilityHelp() != help { target.setAccessibilityHelp(help) }
        }
        var hovered: ASCIIPlanetaryMotion.Planet?
        if backdrop.art.camera.planet == nil, NSApp.isActive, let window, window.isVisible {
            let pointer = superview?.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                ?? window.mouseLocationOutsideOfEventStream
            hovered = (hitTest(pointer) as? SolarPlanetButton)?.planet
        }
        backdrop.art.hover(hovered)
    }

    func refreshAppearance() {
        if let backdrop { refresh(backdrop.planetPlacements) }
    }

    @objc private func toggleFocus(_ sender: SolarPlanetButton) {
        guard canInteract(), !sender.isHidden, let backdrop, backdrop.animation == .earth else { return }
        backdrop.focusedPlanet = backdrop.focusedPlanet == sender.planet ? nil : sender.planet
    }
}

final class Agent: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var configuration: Configuration
    let gate = KeyboardGate()
    let network = DispatchQueue(label: "local.nightlock.requests")
    var windows: [ShieldWindow] = []
    var panel: NSPanel?
    var input: ShieldCodeDisplay?
    var message: NSTextField?
    var countdown: NSTextField?
    var extendButton: NSButton?
    var sleepButton: NSButton?
    var pairingButton: NightActionButton?
    private var pairingStatusView: AuthenticatorStatusView?
    private weak var pairingHost: NSView?
    private(set) var pairingOverlay: ShieldPairingOverlay?
    private var pairingExpiry: TimeInterval?
    private var pairingOpening = false
    private(set) var readingCodePasteboard = false
    private var animationPicker: ShieldAnimationPicker?
    private var animation = AppPreferences.shieldAnimation
    private var displayActivity: NSObjectProtocol?
    var remainingLabel: NSTextField?
    var panelText: NSTextField?
    var polling = false
    var acting = false
    var quitting = false
    var sleeping = false
    var wokeFlag = false
    var latest: Reply? {
        didSet {
            if oldValue?.paired != latest?.paired {
                refreshShieldAuthenticatorAppearance()
            }
            updateShieldAuthenticatorAvailability()
        }
    }
    var allowedUntil: Date?
    var lifecycle = ShieldLifecycle()
    var lastFocusAttempt: TimeInterval = 0
    var lastConfigurationRead: TimeInterval = 0
    let exchange: ([String: Any]) throws -> Reply
    let saveAnimation: (ShieldAnimation) -> Void
    let saveAccent: (InterfaceAccent) -> Void
    private let readCodePasteboard: () -> String?
    let terminate: () -> Void
    let openDashboard: () -> Void
    var readRuntime: () -> Marker? = marker

    init(configuration: Configuration,
         exchange: @escaping ([String: Any]) throws -> Reply = request,
         saveAnimation: @escaping (ShieldAnimation) -> Void = AppPreferences.saveShieldAnimation,
         saveAccent: @escaping (InterfaceAccent) -> Void = AppPreferences.saveAccent,
         readCodePasteboard: @escaping () -> String? = { NSPasteboard.general.string(forType: .string) },
         terminate: @escaping () -> Void = { NSApp.terminate(nil) },
         openDashboard: @escaping () -> Void = Agent.openInstalledDashboard) {
        self.configuration = configuration
        self.exchange = exchange
        self.saveAnimation = saveAnimation
        self.saveAccent = saveAccent
        self.readCodePasteboard = readCodePasteboard
        self.terminate = terminate
        self.openDashboard = openDashboard
        super.init()
        gate.paste = { [weak self] in self?.pasteDisplayedCode() }
    }

    deinit { endDisplayActivity() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(preferencesChanged), name: AppPreferences.changed, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(focusShield), name: Notification.Name("local.nightlock.focus-shield"), object: nil)
        gate.pointerAllowed = { [weak self] point in self?.allowsPointer(at: point) == true }
        gate.digit = { [weak self] digit in self?.appendDigit(digit) }
        gate.erase = { [weak self] in
            guard let self = self, !self.acting, let field = self.displayedCode else { return }
            field.deleteDigit()
        }
        gate.failed = { [weak self] in
            self?.gate.stop()
            self?.endDisplayActivity()
            self?.dismissPairing()
            self?.latest = nil
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        if configuration.mode != "production" { showTestPanel() }
        tick()
    }

    @objc func preferencesChanged() {
        UserDefaults.standard.synchronize()
        AppPreferences.applyAppearance()
        func update(_ view: NSView) {
            if let key = view.identifier?.rawValue, key.hasPrefix("l10n.") {
                let text = L10n.text(String(key.dropFirst(5)))
                if let label = view as? NSTextField { label.stringValue = text }
                if let button = view as? NSButton { button.title = text }
                if key == "l10n.lockRemaining" || key == "l10n.testRemaining" {
                    (view as? NSTextField)?.textColor = ShieldDesign.accent
                    remainingLabel?.setAccessibilityLabel(text)
                }
            }
            (view as? SolarPlanetControls)?.refreshAppearance()
            for child in view.subviews { update(child) }
            view.needsDisplay = true
        }
        for window in windows { if let content = window.contentView { update(content) } }
        animationPicker?.refreshSelection()
        refreshShieldAuthenticatorAppearance()
        pairingOverlay?.codeDisplay.setAccessibilityLabel(L10n.text("confirmFromAuthenticator"))
        pairingOverlay?.refreshStatusAppearance()
        remainingLabel?.textColor = ShieldDesign.accent
        input?.setAccessibilityLabel(L10n.text("code"))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting ? .terminateNow : .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if locallyBlocked() { focusShield(); return true }
        openDashboard()
        return true
    }

    private static func openInstalledDashboard() {
        let publicApp = URL(fileURLWithPath: "/Applications/NightLock.app", isDirectory: true)
        let usingPublicApp = FileManager.default.fileExists(atPath: publicApp.path)
        let app = usingPublicApp ? publicApp : Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        let dashboardRunning = usingPublicApp && NSRunningApplication.runningApplications(
            withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.nightlock.app"
        ).contains { $0.bundleURL?.standardizedFileURL.path == app.path }
        configuration.createsNewApplicationInstance = !dashboardRunning
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    @objc func focusShield() {
        guard locallyBlocked(), sessionUnlocked(), !sleeping else { return }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKeyAndOrderFront(nil)
    }

    func allowsPointer(at point: CGPoint) -> Bool {
        let candidates: [NSWindow] = windows + (panel.map { [$0] } ?? [])
        guard let firstScreen = NSScreen.screens.first else { return false }
        let cocoaPoint = NSPoint(x: point.x, y: firstScreen.frame.maxY-point.y)
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for row in rows {
            guard let values = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: values as CFDictionary), rect.contains(point),
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            guard row[kCGWindowOwnerPID as String] as? Int == Int(getpid()),
                  let number = row[kCGWindowNumber as String] as? Int,
                  let window = candidates.first(where: { $0.windowNumber == number && $0.isVisible }) else { return false }
            return Self.allowsPointer(in: window, at: cocoaPoint)
        }
        return false
    }

    static func allowsPointer(in window: NSWindow, at screenPoint: NSPoint) -> Bool {
        guard let content = window.contentView else { return false }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let point = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        var hit = content.hitTest(point)
        while let view = hit {
            if let button = view as? NSButton { return button.isEnabled }
            hit = view.superview
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { releaseInput() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { testStop(); return false }
    @objc func willSleep() {
        sleeping = true
        dismissPairing()
        endDisplayActivity()
        gate.stop()
    }
    @objc func didWake() { sleeping = false; wokeFlag = true; tick() }

    func shouldQuit() -> Bool {
        if configuration.mode != "production", Date().timeIntervalSince1970 >= configuration.testUntil { return true }
        guard let value = readRuntime() else { return false }
        return value.paused || value.generation != configuration.generation
    }

    func finish() {
        guard !quitting else { return }
        quitting = true
        releaseInput()
        panel?.orderOut(nil)
        terminate()
    }

    func releaseInput() {
        gate.stop()
        hideShield()
    }

    private func updateDisplayActivity() {
        guard configuration.mode == "production", latest?.automaticSleep == false, latest?.inputReady == true,
              latest?.sleepPending != true, !sleeping, locallyBlocked(), gate.enabled,
              windows.contains(where: \.isVisible) else {
            endDisplayActivity()
            return
        }
        if displayActivity == nil {
            displayActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled],
                                                                    reason: "Show the active NightLock timer")
        }
    }

    private func endDisplayActivity() {
        guard let displayActivity else { return }
        ProcessInfo.processInfo.endActivity(displayActivity)
        self.displayActivity = nil
    }

    func locallyBlocked() -> Bool {
        if configuration.mode == "control" { return false }
        if let deadline = allowedUntil, Date() < deadline { return false }
        return configuration.mode == "shield" || latest?.blocked == true
    }

    func updateRemaining(at now: Double = Date().timeIntervalSince1970) {
        let deadline = configuration.mode == "production" ? latest?.periodEnd : configuration.testUntil
        let value = ShieldDesign.remaining(until: deadline, now: now)
        if remainingLabel?.stringValue != value { remainingLabel?.stringValue = value }
    }

    func tick() {
        guard !quitting else { return }
        if shouldQuit() {
            if acting { releaseInput() }
            else { finish() }
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        if let expiry = pairingExpiry, uptime >= expiry {
            dismissPairing()
            setShieldMessage("pairExpired", error: true)
        }
        if uptime - lastConfigurationRead >= 1 {
            lastConfigurationRead = uptime
            if let current = try? loadConfiguration(), current.generation == configuration.generation {
                configuration = current
            }
        }
        let unlocked = sessionUnlocked()
        if locallyBlocked() && unlocked && !sleeping { showShield() } else { hideShield() }
        updateRemaining()
        if configuration.mode != "production" {
            let remaining = max(0, Int(ceil(configuration.testUntil - Date().timeIntervalSince1970)))
            panelText?.stringValue = L10n.text("test", String(remaining))
            if windows.isEmpty && unlocked && !sleeping {
                if panel?.isVisible == false { panel?.orderFrontRegardless() }
            } else if panel?.isVisible == true { panel?.orderOut(nil) }
        }
        guard !polling, !acting else { return }
        polling = true
        let ready = !windows.isEmpty && gate.enabled
        let woke = wokeFlag
        wokeFlag = false
        network.async { [weak self] in
            guard let self = self else { return }
            let reply = try? self.exchange(["command": "status", "agent": true,
                                      "unlocked": unlocked, "ready": ready, "woke": woke])
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.polling = false
                self.handleStatusReply(reply)
            }
        }
    }

    func handleStatusReply(_ reply: Reply?, at now: TimeInterval = Date().timeIntervalSince1970) {
        guard !quitting else { return }
        if let reply, reply.ok { apply(reply) }
        else if shouldQuit() || confirmedBlockEnded(at: now) { finish() }
        else {
            endDisplayActivity()
            setShieldMessage("offline", error: true)
        }
    }

    private func confirmedBlockEnded(at now: TimeInterval) -> Bool {
        guard configuration.mode == "production", latest?.blocked == true,
              let deadline = latest?.periodEnd else { return false }
        return now >= deadline
    }

    func apply(_ reply: Reply) {
        let pairedBefore = latest?.paired
        let sleepWasPending = latest?.sleepPending == true
        latest = reply
        if reply.paused == true || (configuration.mode == "production" && reply.blocked == false) {
            finish()
            return
        }
        if let paired = reply.paired, paired != pairedBefore {
            setShieldMessage(paired ? nil : "unpaired")
            if let overlay = pairingOverlay, overlay.isEnrollment == paired { dismissPairing(notify: false) }
        }
        allowedUntil = reply.allowedUntil.map { Date(timeIntervalSince1970: $0) }
        updateRemaining()
        extendButton?.isEnabled = reply.extensionAvailable == true
        countdown?.stringValue = L10n.text("sleep", String(max(0, Int(ceil(reply.sleepIn ?? 20)))))
        countdown?.isHidden = configuration.mode == "production" ? reply.automaticSleep != true
            : configuration.testSleepEnabled == false
        if reply.sleepPending == true {
            dismissPairing()
            gate.stop()
            extendButton?.isEnabled = false
            setShieldMessage("goingToSleep")
        } else if reply.sleepError == true {
            setShieldMessage("sleepFailed", error: true)
        } else if sleepWasPending {
            setShieldMessage(reply.paired == false ? "unpaired" : nil)
        }
        sleepButton?.isEnabled = reply.sleepPending != true
        if reply.blocked == false { hideShield() }
        if reply.sleepPending != true, let retry = reply.retryAfter, retry > 0 {
            setShieldMessage("retry", value: String(retry), error: true)
        }
        updateDisplayActivity()
    }

    func showShield() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { hideShield(); return }
        let geometry = screens.map {
            DisplayGeometry(id: ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0,
                            frame: $0.frame)
        }
        let change = lifecycle.reconcile(blocked: true, displays: geometry)
        if change == .enter || change == .layout {
            dismissPairing()
            let digits = input?.digits ?? ""
            for window in windows { window.orderOut(nil) }
            windows.removeAll()
            for (index, screen) in screens.enumerated() {
                let window = ShieldWindow(contentRect: screen.frame, styleMask: .borderless,
                                          backing: .buffered, defer: false, screen: screen)
                window.setFrame(screen.frame, display: true)
                window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                window.backgroundColor = .windowBackgroundColor
                window.isReleasedWhenClosed = false
                if index == 0 { buildContent(window) }
                else {
                    let backdrop = ShieldBackdrop()
                    backdrop.animation = animation
                    window.contentView = backdrop
                    attachPlanetControls(to: backdrop)
                }
                windows.append(window)
            }
            input?.digits = digits
        }
        if change == .enter {
            NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableAppleMenu,
                .disableProcessSwitching, .disableForceQuit, .disableHideApplication, .disableSessionTermination]
        }
        if change == .enter || change == .layout {
            for window in windows { window.orderFrontRegardless() }
            NSApp.activate(ignoringOtherApps: true)
            windows.first?.makeKeyAndOrderFront(nil)
            lastFocusAttempt = ProcessInfo.processInfo.systemUptime
        } else if !NSApp.isActive && ProcessInfo.processInfo.systemUptime - lastFocusAttempt >= 1 {
            lastFocusAttempt = ProcessInfo.processInfo.systemUptime
            NSApp.activate(ignoringOtherApps: true)
            windows.first?.makeKeyAndOrderFront(nil)
        }
        if !sleeping && latest?.sleepPending != true {
            if !gate.start() { endDisplayActivity() }
        } else {
            gate.stop()
            endDisplayActivity()
        }
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    func buildContent(_ window: NSWindow) {
        let backdrop = ShieldBackdrop()
        backdrop.animation = animation
        window.contentView = backdrop
        let compact = window.frame.height < 650
        let width = min(600, max(300, window.frame.width - 44))

        func label(_ key: String, size: CGFloat, weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor) -> NSTextField {
            let label = NSTextField(wrappingLabelWithString: L10n.text(key))
            label.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
            label.font = .systemFont(ofSize: size, weight: weight)
            label.textColor = color
            label.alignment = .center
            label.preferredMaxLayoutWidth = width
            label.isSelectable = false
            return label
        }
        func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = spacing
            return stack
        }
        func button(_ key: String, action: Selector, emphasized: Bool = false) -> NSButton {
            let button = NightActionButton(title: L10n.text(key), target: self, action: action)
            button.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
            button.isBordered = false
            button.emphasized = emphasized
            return button
        }

        let brand = label("shieldBrand", size: 13, weight: .medium, color: .secondaryLabelColor)
        let title = label("title", size: compact ? 24 : 34, weight: .semibold)
        let schedule = NSTextField(wrappingLabelWithString: L10n.schedule(configuration.shieldSchedule))
        schedule.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        schedule.textColor = .secondaryLabelColor
        schedule.alignment = .center
        let heading = column([brand, title, schedule], spacing: 6)

        let timeCaption = label(configuration.mode == "production" ? "lockRemaining" : "testRemaining",
                                size: 14, weight: .semibold, color: ShieldDesign.accent)
        let remaining = NSTextField(labelWithString: "––:––:––")
        let timerSize: CGFloat = compact ? 65 : 102
        let timerFont = NSFont.monospacedDigitSystemFont(ofSize: timerSize, weight: .medium)
        let timerWidth = ("88:88:88" as NSString).size(withAttributes: [.font: timerFont]).width
        let fittingSize = floor(timerSize * min(1, (width - 8) / timerWidth))
        remaining.font = .monospacedDigitSystemFont(ofSize: fittingSize, weight: .medium)
        remaining.textColor = ShieldDesign.accent
        remaining.alignment = .center
        remaining.setAccessibilityLabel(timeCaption.stringValue)
        let sleepCountdown = NSTextField(labelWithString: L10n.text("sleep", "20"))
        sleepCountdown.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        sleepCountdown.textColor = .secondaryLabelColor
        let automaticSleep = configuration.mode != "shield" || configuration.testSleepEnabled != false
        let hero = column(automaticSleep ? [timeCaption, remaining, sleepCountdown] : [timeCaption, remaining], spacing: 2)
        if configuration.mode == "production" { sleepCountdown.isHidden = latest?.automaticSleep != true }
        hero.detachesHiddenViews = true

        let field = ShieldCodeDisplay(label: L10n.text("code"))
        field.onRetry = { [weak self] in
            if let retry = self?.latest?.retryAfter, retry > 0 {
                self?.setShieldMessage("retry", value: String(retry), error: true)
            } else {
                self?.setShieldMessage(self?.latest?.paired == false ? "unpaired" : nil)
            }
        }
        let feedback = NSTextField(wrappingLabelWithString: latest?.paired == false ? L10n.text("unpaired") : "")
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        feedback.alignment = .center
        feedback.isSelectable = false
        let unlockHint = label("authenticatorHint", size: 12, color: .secondaryLabelColor)
        let prompt = label("code", size: 13, weight: .medium)
        let codeControls = column([prompt, field, unlockHint, feedback], spacing: 6)
        let extend = button("minutes", action: #selector(Agent.extend), emphasized: true)
        extend.isEnabled = latest?.extensionAvailable == true
        let sleep = button("sleepNow", action: #selector(Agent.sleepNow))
        sleep.isEnabled = latest?.sleepPending != true
        sleep.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(sleep)
        backdrop.protectedControls.append(sleep)
        let margin: CGFloat = compact ? 16 : 32
        let isRTL = AppPreferences.isRTL
        let sleepEdge = isRTL
            ? sleep.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
            : sleep.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
        NSLayoutConstraint.activate([
            sleepEdge,
            sleep.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -margin)
        ])
        var footerTop = sleep.topAnchor
        if configuration.mode != "production" {
            let stop = button("cancelTest", action: #selector(testStop))
            stop.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(stop)
            backdrop.protectedControls.append(stop)
            let stopEdge = isRTL
                ? stop.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
                : stop.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
            NSLayoutConstraint.activate([stopEdge, stop.centerYAnchor.constraint(equalTo: sleep.centerYAnchor)])
            footerTop = stop.topAnchor
        }
        let stack = column([heading, hero, extend, codeControls], spacing: compact ? 10 : 23)
        stack.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(stack)
        backdrop.protectedContent = stack
        let center = hero.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor)
        center.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            center,
            stack.topAnchor.constraint(greaterThanOrEqualTo: backdrop.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: footerTop, constant: -10),
            stack.widthAnchor.constraint(equalToConstant: width),
            schedule.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            prompt.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            unlockHint.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            feedback.widthAnchor.constraint(equalToConstant: width),
            feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 15)
        ])
        let pairing = NightActionButton()
        pairing.target = self
        pairing.action = #selector(openShieldAuthenticator)
        pairing.isBordered = false
        let pairingStatus = AuthenticatorStatusView(paired: latest?.paired)
        let pairingControls = column([pairingStatus, pairing], spacing: 5)
        pairingControls.alignment = isRTL ? .right : .left
        pairingControls.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(pairingControls)
        backdrop.protectedControls.append(pairingControls)
        let pairingEdge = isRTL
            ? pairingControls.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
            : pairingControls.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
        NSLayoutConstraint.activate([
            pairingEdge,
            pairingControls.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: margin)
        ])
        pairingButton = pairing
        pairingStatusView = pairingStatus
        pairingHost = backdrop
        refreshShieldAuthenticatorAppearance()
        updateShieldAuthenticatorAvailability()

        let pickerInset = 2 * margin + pairingControls.fittingSize.width + 8
        let pickerWidth = window.frame.width - pickerInset
        let picker = ShieldAnimationPicker(selected: animation, availableWidth: pickerWidth) { [weak self] choice in
            self?.selectAnimation(choice)
        } onAccent: { [weak self] choice in
            self?.selectAccent(choice)
        }
        picker.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(picker)
        backdrop.protectedControls.append(picker)
        let pickerEdge = isRTL
            ? picker.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
            : picker.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
        let pickerInsideEdge = isRTL
            ? picker.rightAnchor.constraint(lessThanOrEqualTo: pairingControls.leftAnchor, constant: -8)
            : picker.leftAnchor.constraint(greaterThanOrEqualTo: pairingControls.rightAnchor, constant: 8)
        NSLayoutConstraint.activate([
            pickerEdge,
            picker.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: margin),
            pickerInsideEdge
        ])
        animationPicker = picker
        attachPlanetControls(to: backdrop, reservedViews: [extend, field])
        input = field
        message = feedback
        countdown = sleepCountdown
        remainingLabel = remaining
        extendButton = extend
        sleepButton = sleep
        updateRemaining()
    }

    private func attachPlanetControls(to backdrop: ShieldBackdrop, reservedViews: [NSView] = []) {
        let controls = SolarPlanetControls(backdrop: backdrop, reservedViews: reservedViews) { [weak self] in
            guard let self else { return false }
            return self.locallyBlocked() && !self.acting && !self.quitting && !self.sleeping
                && !self.pairingOpening && self.pairingOverlay == nil && self.latest?.sleepPending != true
        }
        backdrop.addSubview(controls)
        controls.refreshAppearance()
    }

    private func selectAnimation(_ choice: ShieldAnimation) {
        guard choice != animation else { return }
        animation = choice
        saveAnimation(choice)
        for window in windows {
            guard let backdrop = window.contentView as? ShieldBackdrop else { continue }
            if choice != .earth { backdrop.focusedPlanet = nil }
            backdrop.animation = choice
        }
    }

    private func selectAccent(_ choice: InterfaceAccent) {
        guard choice != AppPreferences.accent else { return }
        saveAccent(choice)
        preferencesChanged()
    }

    func hideShield() {
        endDisplayActivity()
        gate.stop()
        dismissPairing()
        guard lifecycle.reconcile(blocked: false, displays: []) == .leave else { return }
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        input = nil; message = nil; countdown = nil; extendButton = nil
        sleepButton = nil; remainingLabel = nil
        pairingButton = nil
        pairingStatusView = nil
        pairingHost = nil
        animationPicker = nil
        NSApp.presentationOptions = []
    }

    func showTestPanel() {
        guard configuration.mode != "production" else { return }
        let panel = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 470, height: 185),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = L10n.text("test", "60")
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let text = NSTextField(wrappingLabelWithString: L10n.text("unknown"))
        text.alignment = .center
        text.font = .systemFont(ofSize: 15)
        let button = NSButton(title: L10n.text("cancelTest"), target: self, action: #selector(testStop))
        button.bezelStyle = .rounded
        button.controlSize = .large
        let stack = NSStackView(views: [text, button])
        stack.orientation = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: panel.contentView!.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: panel.contentView!.centerYAnchor),
            stack.widthAnchor.constraint(equalToConstant: 425),
            text.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        panel.center()
        if configuration.mode == "control" { panel.orderFrontRegardless() }
        self.panel = panel; panelText = text
    }

    private var displayedCode: ShieldCodeDisplay? { pairingOverlay?.codeDisplay ?? input }

    private var canPasteDisplayedCode: Bool {
        !acting && !quitting && !sleeping && locallyBlocked() && latest?.sleepPending != true
            && latest?.inputReady != false && (latest?.paired == true || pairingOverlay != nil)
    }

    private func pasteDisplayedCode() {
        guard canPasteDisplayedCode, !readingCodePasteboard, let field = displayedCode else { return }
        let digitsBeforePaste = field.digits
        readingCodePasteboard = true
        // Fetching Universal Clipboard can wait on another device. Keep it outside the event tap.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak field, readCodePasteboard] in
            let text = readCodePasteboard()
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self else { return }
                self.readingCodePasteboard = false
                guard self.canPasteDisplayedCode, let field, self.displayedCode === field,
                      field.digits == digitsBeforePaste, let text, field.replaceWithPastedCode(text) else { return }
                self.submitDisplayedCodeIfComplete(field)
            }
        }
    }

    func appendDigit(_ digit: String) {
        guard !acting, let field = displayedCode else { return }
        field.appendDigit(digit)
        submitDisplayedCodeIfComplete(field)
    }

    private func submitDisplayedCodeIfComplete(_ field: ShieldCodeDisplay) {
        if pairingOverlay == nil, QRWindow.validCode(field.digits) { redeem() }
    }

    @objc func extend() { action(["command": "extend"]) }
    @objc func sleepNow() {
        guard !acting else { return }
        endDisplayActivity()
        action(["command": "sleep_now"])
    }
    @objc func testStop() {
        guard configuration.mode != "production" else { return }
        action(["command": "test_stop"])
    }

    private func refreshShieldAuthenticatorAppearance() {
        guard let button = pairingButton else { return }
        let paired = latest?.paired
        button.title = L10n.text("authenticator")
        button.image = AuthenticatorPresentation.qrIcon
        button.imagePosition = AppPreferences.isRTL ? .imageRight : .imageLeft
        button.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight
        button.idleIconColor = paired == true ? NightActionButton.successColor : nil
        button.setAccessibilityLabel(button.title)
        button.toolTip = L10n.text(AuthenticatorPresentation.status(for: paired).key)
        button.setAccessibilityHelp(button.toolTip)
        pairingStatusView?.refresh(paired: paired)
    }

    private func updateShieldAuthenticatorAvailability() {
        pairingButton?.isEnabled = latest?.paired != nil && latest?.inputReady != false
            && latest?.sleepPending != true && !pairingOpening
    }

    @objc private func openShieldAuthenticator() {
        guard !acting, !quitting, pairingOverlay == nil, locallyBlocked(),
              let paired = latest?.paired, pairingButton?.isEnabled == true, let host = pairingHost else { return }
        if paired {
            guard let overlay = try? makeShieldPairingOverlay(host: host) else { return }
            overlay.codeDisplay.digits = input?.digits ?? ""
            showShieldPairingOverlay(overlay, host: host)
            return
        }
        acting = true
        pairingOpening = true
        pairingButton?.isEnabled = false
        network.async { [weak self, weak host] in
            guard let self else { return }
            let reply = try? self.exchange(["command": "shield_pair_begin"])
            let received = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self, weak host] in
                guard let self else { return }
                self.acting = false
                guard let host, self.pairingHost === host, self.pairingOpening, !self.quitting else { return }
                self.pairingOpening = false
                self.updateShieldAuthenticatorAvailability()
                guard let reply, reply.ok, let uri = reply.pairingUri,
                      let lifetime = reply.pairingExpiresIn, lifetime.isFinite, lifetime > 0,
                      let overlay = try? self.makeShieldPairingOverlay(host: host, uri: uri) else {
                    if reply?.ok == true { self.cancelPairingRequest() }
                    self.showPairingError(reply)
                    return
                }
                self.pairingExpiry = received + lifetime
                self.showShieldPairingOverlay(overlay, host: host)
            }
        }
    }

    private func makeShieldPairingOverlay(host: NSView, uri: String? = nil) throws -> ShieldPairingOverlay {
        try ShieldPairingOverlay(uri: uri, available: host.bounds.size, target: self,
                                close: #selector(closeShieldPairing), submit: #selector(submitShieldPairing))
    }

    private func showShieldPairingOverlay(_ overlay: ShieldPairingOverlay, host: NSView) {
        input?.digits = ""
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: host.topAnchor), overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            overlay.leftAnchor.constraint(equalTo: host.leftAnchor), overlay.rightAnchor.constraint(equalTo: host.rightAnchor)
        ])
        pairingOverlay = overlay
        host.layoutSubtreeIfNeeded()
        for button in [overlay.closeButton, overlay.confirmation] { host.window?.invalidateCursorRects(for: button) }
        NSCursor.arrow.set()
    }

    @objc private func closeShieldPairing() {
        if pairingOverlay?.isSubmitting != true { dismissPairing() }
    }

    @objc private func submitShieldPairing() {
        guard !acting, let overlay = pairingOverlay, !overlay.isSubmitting,
              QRWindow.validCode(overlay.codeDisplay.digits) else { return }
        if overlay.isEnrollment { confirmPairing(overlay) }
        else { redeem() }
    }

    private func cancelPairingRequest() {
        network.async { [exchange] in _ = try? exchange(["command": "shield_pair_cancel"]) }
    }

    private func dismissPairing(notify: Bool = true) {
        guard pairingOpening || pairingOverlay != nil else { return }
        let hadEnrollment = pairingOpening || pairingOverlay?.isEnrollment == true
        pairingOpening = false
        pairingOverlay?.codeDisplay.digits = ""
        pairingOverlay?.removeFromSuperview()
        pairingOverlay = nil
        pairingExpiry = nil
        updateShieldAuthenticatorAvailability()
        if notify && hadEnrollment { cancelPairingRequest() }
    }

    private func confirmPairing(_ overlay: ShieldPairingOverlay) {
        let code = overlay.codeDisplay.digits
        overlay.codeDisplay.digits = ""
        overlay.isSubmitting = true
        acting = true
        network.async { [weak self, weak overlay] in
            guard let self else { return }
            let reply = try? self.exchange(["command": "shield_pair_confirm", "code": code])
            DispatchQueue.main.async { [weak self, weak overlay] in
                guard let self else { return }
                self.acting = false
                if let reply, reply.ok, reply.paired == true {
                    self.dismissPairing(notify: false)
                    self.apply(reply)
                    self.setShieldMessage("pairDone")
                    return
                }
                guard let overlay, self.pairingOverlay === overlay else { return }
                overlay.isSubmitting = false
                switch reply?.error {
                case "pairing_attempts_exhausted":
                    self.dismissPairing(notify: false)
                    self.input?.showInvalidCode()
                case "pairing_expired", "pairing_unavailable":
                    self.dismissPairing(notify: false)
                default:
                    break
                }
                self.showPairingError(reply)
            }
        }
    }

    private func showPairingError(_ reply: Reply?) {
        let key: String
        let value: String?
        switch reply?.error {
        case "pairing_invalid_code": key = "pairTryAgain"; value = nil
        case "pairing_attempts_exhausted": key = "pairAttemptsExhausted"; value = nil
        case "pairing_rate_limited": key = "retry"; value = String(reply?.retryAfter ?? 1)
        case "pairing_expired": key = "pairExpired"; value = nil
        case "pairing_busy": key = "pairBusy"; value = nil
        default: key = "pairFailed"; value = nil
        }
        if let overlay = pairingOverlay {
            if reply?.error == "pairing_invalid_code" { overlay.codeDisplay.showInvalidCode() }
            overlay.showMessage(key, value: value, error: true)
        } else {
            setShieldMessage(key, value: value, error: true)
        }
    }

    private func setShieldMessage(_ key: String?, value: String? = nil, error: Bool = false) {
        message?.identifier = value == nil ? key.map { NSUserInterfaceItemIdentifier("l10n.\($0)") } : nil
        message?.stringValue = key.map { key in value.map { L10n.text(key, $0) } ?? L10n.text(key) } ?? ""
        message?.textColor = error ? ShieldCodeDisplay.errorColor : .secondaryLabelColor
    }
    func redeem() {
        guard !acting, pairingOverlay?.isEnrollment != true, let field = displayedCode,
              QRWindow.validCode(field.digits) else { return }
        let code = field.digits
        field.digits = ""
        pairingOverlay?.isSubmitting = true
        action(["command": "redeem", "code": code])
    }

    private func showActionError(_ key: String, value: String? = nil) {
        if let overlay = pairingOverlay, !overlay.isEnrollment {
            overlay.showMessage(key, value: value, error: true)
        } else {
            setShieldMessage(key, value: value, error: true)
        }
    }

    func action(_ object: [String: Any]) {
        guard !acting else { return }
        acting = true
        network.async { [weak self] in
            guard let self = self else { return }
            let reply = try? self.exchange(object)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.acting = false
                if object["command"] as? String == "redeem" { self.pairingOverlay?.isSubmitting = false }
                if let reply = reply, reply.ok {
                    if object["command"] as? String == "redeem", reply.redeemed == true {
                        self.releaseInput()
                        self.openDashboard()
                    }
                    self.apply(reply)
                }
                else if self.shouldQuit() || (reply == nil && self.confirmedBlockEnded(at: Date().timeIntervalSince1970)) {
                    self.finish()
                }
                else if object["command"] as? String == "sleep_now" {
                    self.setShieldMessage("sleepFailed", error: true)
                }
                else if reply?.error == "extension_used" {
                    self.setShieldMessage("used")
                } else if reply?.error == "rate_limited" {
                    self.showActionError("retry", value: String(reply?.retryAfter ?? 300))
                } else if reply?.error == "not_paired" {
                    self.showActionError("notPaired")
                } else if reply?.error == "invalid_or_used_code" {
                    self.displayedCode?.showInvalidCode()
                    self.showActionError("invalidCode")
                } else if reply != nil {
                    self.showActionError("failed")
                } else if self.pairingOverlay != nil {
                    self.showActionError("offline")
                } else {
                    self.panelText?.stringValue = L10n.text("offline")
                }
            }
        }
    }
}

@main
struct NightLock {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        #if !NIGHTLOCK_RELEASE
        if args.first == "--render-dashboard", args.count >= 2 {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            // Keep the former theme argument slot for existing preview commands.
            AppPreferences.previewLanguage = args.count > 3 ? args[3] : "ru"
            if args.count > 4 { AppPreferences.previewAccent = InterfaceAccent(rawValue: args[4]) }
            AppPreferences.applyAppearance()
            let dashboard = DashboardController()
            let window = dashboard.makeWindow()
            if args.dropFirst(5).first == "saved" { dashboard.showScheduleSaved() }
            window.contentView!.layoutSubtreeIfNeeded()
            let view = window.contentView!
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
            do { try data.write(to: URL(fileURLWithPath: args[1])) }
            catch { exit(1) }
            return
        }
        if args.first == "--self-test-ui" {
            do { try UIDiagnostics.run() }
            catch { fputs("Offscreen UI check failed.\n", stderr); exit(1) }
            return
        }
        if args.first == "--render-preview", args.count >= 2 {
            // Render the actual shield view for visual QA. No windows are shown,
            // no event tap is created, and no service or power command is invoked.
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            AppPreferences.applyAppearance()
            AppPreferences.previewLanguage = args.count > 3 ? args[3] : "ru"
            if args.count > 5 { AppPreferences.previewAccent = InterfaceAccent(rawValue: args[5]) }
            let config = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
                endMinute: 480, timeZone: "Etc/GMT-3", mode: "production",
                testUntil: 0, generation: "render-only")
            let agent = Agent(configuration: config)
            let now = Date().timeIntervalSince1970
            agent.latest = try? UIDiagnostics.reply(["ok": true, "extensionAvailable": true, "paired": true,
                "periodEnd": now + 8 * 3600 + 37 * 60 + 6])
            var previewSize = NSSize(width: 1280, height: 800)
            if args.count > 8, let width = Int(args[7]), let height = Int(args[8]),
               (320...3840).contains(width), (400...2160).contains(height) {
                previewSize = NSSize(width: width, height: height)
            }
            let window = ShieldWindow(contentRect: NSRect(origin: .zero, size: previewSize),
                styleMask: .borderless, backing: .buffered, defer: false)
            agent.buildContent(window)
            agent.updateRemaining(at: now)
            if let backdrop = window.contentView as? ShieldBackdrop {
                backdrop.animation = args.count > 6 ? ShieldAnimation(rawValue: args[6]) ?? .radioWaves : .radioWaves
                if args.count > 4, let phase = Double(args[4]), (0...3600).contains(phase) {
                    backdrop.art.previewTime = phase
                }
                if backdrop.animation == .earth, args.count > 9 {
                    backdrop.focusedPlanet = ASCIIPlanetaryMotion.Planet(rawValue: args[9])
                }
            }
            window.contentView!.layoutSubtreeIfNeeded()
            let view = window.contentView!
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
            do { try data.write(to: URL(fileURLWithPath: args[1])) }
            catch { fputs("Unable to save preview.\n", stderr); exit(1) }
            return
        }
        #endif
        if args.first == "--check" {
            print("NightLock v2. Bundle: \(Bundle.main.bundleIdentifier ?? "unknown"). No service started.")
            print("Accessibility: \(AXIsProcessTrusted()). No input is being filtered.")
            return
        }
        if args.first == "--probe-filter" { exit(KeyboardGate.probe() ? 0 : 2) }
        if args.first == "--permissions" || args.first == "--repair-permissions" {
            exit(PermissionRepair.request(repair: args.first == "--repair-permissions") ? 0 : 1)
        }
        let app = NSApplication.shared
        AppPreferences.applyAppearance()
        if args.isEmpty || args.first?.hasPrefix("-psn_") == true {
            let controller = DashboardController()
            app.delegate = controller
            app.setActivationPolicy(.regular)
            withExtendedLifetime(controller) { app.run() }
            return
        }
        if args.first == "--configure-authenticator" {
            let controller = PairingShortcut()
            app.setActivationPolicy(.accessory)
            app.delegate = controller
            withExtendedLifetime(controller) { app.run() }
            return
        }
        if args.first == "--pairing-qr" || args.first == "--pairing-qr-confirm" {
            do {
                app.setActivationPolicy(.regular)
                let data = FileHandle.standardInput.readDataToEndOfFile()
                guard let uri = String(data: data, encoding: .utf8) else { throw LocalError.configuration }
                if args.count > 1 { AppPreferences.previewLanguage = args[1] }
                let controller = QRWindow(confirm: args.first == "--pairing-qr-confirm")
                try controller.show(uri: uri)
                withExtendedLifetime(controller) { app.run() }
            } catch { fputs("Unable to display pairing QR. No key was logged.\n", stderr); exit(1) }
            return
        }
        guard args.first == "--agent" else {
            print("Usage: NightLock --agent | --check | --permissions | --probe-filter | --pairing-qr")
            return
        }
        do {
            let config = try loadConfiguration()
            guard getuid() == config.targetUID else { return }
            if marker()?.paused == true || (config.mode != "production" && Date().timeIntervalSince1970 >= config.testUntil) {
                return
            }
            app.setActivationPolicy(.accessory)
            let controller = Agent(configuration: config)
            app.delegate = controller
            withExtendedLifetime(controller) { app.run() }
        } catch {
            fputs("NightLock configuration unavailable. No keyboard filter was installed.\n", stderr)
            exit(1)
        }
    }
}
