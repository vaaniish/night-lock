import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

let installPath = "/Library/Application Support/NightLock"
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
    let sleepPending: Bool?
    let error: String?
    let timeZone: String?
    let periodEnd: Double?
    let inputReady: Bool?
    let testSleepEnabled: Bool?
    let sleepError: Bool?
    let pairingUri: String?
    let pairingExpiresIn: Double?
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
    var pairingButton: ShieldPairingButton?
    private weak var pairingHost: NSView?
    private(set) var pairingOverlay: ShieldPairingOverlay?
    private var pairingExpiry: TimeInterval?
    private var pairingOpening = false
    private var animationPicker: ShieldAnimationPicker?
    private var animation = AppPreferences.shieldAnimation
    var remainingLabel: NSTextField?
    var panelText: NSTextField?
    var polling = false
    var acting = false
    var quitting = false
    var sleeping = false
    var wokeFlag = false
    var latest: Reply?
    var allowedUntil: Date?
    var dashboard: DashboardController?
    var lifecycle = ShieldLifecycle()
    var lastFocusAttempt: TimeInterval = 0
    var lastConfigurationRead: TimeInterval = 0
    let exchange: ([String: Any]) throws -> Reply
    let saveAnimation: (ShieldAnimation) -> Void
    let terminate: () -> Void

    init(configuration: Configuration,
         exchange: @escaping ([String: Any]) throws -> Reply = request,
         saveAnimation: @escaping (ShieldAnimation) -> Void = AppPreferences.saveShieldAnimation,
         terminate: @escaping () -> Void = { NSApp.terminate(nil) }) {
        self.configuration = configuration
        self.exchange = exchange
        self.saveAnimation = saveAnimation
        self.terminate = terminate
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(preferencesChanged), name: AppPreferences.changed, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(focusShield), name: Notification.Name("local.nightlock.focus-shield"), object: nil)
        gate.pointerAllowed = { [weak self] point in self?.allowsPointer(at: point) == true }
        gate.digit = { [weak self] digit in self?.appendDigit(digit) }
        gate.erase = { [weak self] in
            guard let self = self, !self.acting, let field = self.displayedCode else { return }
            if !field.digits.isEmpty { field.digits.removeLast() }
        }
        gate.failed = { [weak self] in
            self?.gate.stop()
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
            for child in view.subviews { update(child) }
            view.needsDisplay = true
        }
        for window in windows { if let content = window.contentView { update(content) } }
        animationPicker?.refreshSelection()
        pairingButton?.refreshAppearance()
        pairingOverlay?.codeDisplay.setAccessibilityLabel(L10n.text("confirmFromAuthenticator"))
        remainingLabel?.textColor = ShieldDesign.accent
        input?.setAccessibilityLabel(L10n.text("code"))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting ? .terminateNow : .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if locallyBlocked() { focusShield(); return true }
        if dashboard == nil { dashboard = DashboardController() }
        dashboard?.show()
        return true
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
                  let window = candidates.first(where: { $0.windowNumber == number && $0.isVisible }),
                  let content = window.contentView else { return false }
            let local = content.convert(window.convertPoint(fromScreen: cocoaPoint), from: nil)
            var hit = content.hitTest(local)
            while let view = hit {
                if let button = view as? NSButton { return button.isEnabled }
                hit = view.superview
            }
            return false
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { releaseInput() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { testStop(); return false }
    @objc func willSleep() { sleeping = true; dismissPairing(); gate.stop() }
    @objc func didWake() { sleeping = false; wokeFlag = true; tick() }

    func shouldQuit() -> Bool {
        if configuration.mode != "production", Date().timeIntervalSince1970 >= configuration.testUntil { return true }
        guard let value = marker() else { return false }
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
        if shouldQuit() { finish(); return }
        let uptime = ProcessInfo.processInfo.systemUptime
        if let expiry = pairingExpiry, uptime >= expiry {
            dismissPairing()
            message?.stringValue = L10n.text("pairCancelled")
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
                if let reply = reply, reply.ok { self.apply(reply) }
                else if self.shouldQuit() { self.finish() }
                else { self.message?.stringValue = L10n.text("offline") }
            }
        }
    }

    func apply(_ reply: Reply) {
        let pairedBefore = latest?.paired
        let sleepWasPending = latest?.sleepPending == true
        latest = reply
        if reply.paused == true { finish(); return }
        if let paired = reply.paired, paired != pairedBefore {
            message?.stringValue = paired ? "" : L10n.text("unpaired")
            if paired { dismissPairing(notify: false) }
        }
        pairingButton?.isHidden = reply.paired != false
        pairingButton?.isEnabled = reply.inputReady != false && reply.sleepPending != true
        allowedUntil = reply.allowedUntil.map { Date(timeIntervalSince1970: $0) }
        updateRemaining()
        extendButton?.isEnabled = reply.extensionAvailable == true
        countdown?.stringValue = L10n.text("sleep", String(max(0, Int(ceil(reply.sleepIn ?? 20)))))
        countdown?.isHidden = configuration.mode == "shield" && configuration.testSleepEnabled == false
        if reply.sleepPending == true {
            dismissPairing()
            gate.stop()
            extendButton?.isEnabled = false
            message?.stringValue = L10n.text("goingToSleep")
        } else if reply.sleepError == true {
            message?.stringValue = L10n.text("sleepFailed")
        } else if sleepWasPending {
            message?.stringValue = reply.paired == false ? L10n.text("unpaired") : ""
        }
        sleepButton?.isEnabled = reply.sleepPending != true
        if reply.blocked == false { hideShield() }
        if reply.sleepPending != true, let retry = reply.retryAfter, retry > 0 {
            message?.stringValue = L10n.text("retry", String(retry))
        }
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
        if !sleeping && latest?.sleepPending != true { _ = gate.start() }
        else { gate.stop() }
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

        let field = ShieldCodeDisplay()
        field.setAccessibilityElement(true)
        field.setAccessibilityRole(.textField)
        field.setAccessibilityLabel(L10n.text("code"))
        field.digits = ""
        let feedback = NSTextField(wrappingLabelWithString: latest?.paired == true ? "" : L10n.text("unpaired"))
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        feedback.alignment = .center
        let unlockHint = label("authenticatorHint", size: 12, color: .secondaryLabelColor)
        let codeControls = column([label("code", size: 13, weight: .medium), field, unlockHint, feedback], spacing: 6)
        let extend = button("minutes", action: #selector(Agent.extend), emphasized: true)
        extend.isEnabled = latest?.extensionAvailable == true
        let sleep = button("sleepNow", action: #selector(Agent.sleepNow))
        sleep.isEnabled = latest?.sleepPending != true
        sleep.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(sleep)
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
        if DistributionSettings.testControlsEnabled && configuration.mode != "production" {
            let stop = button("cancelTest", action: #selector(testStop))
            stop.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(stop)
            let stopEdge = isRTL
                ? stop.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
                : stop.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
            NSLayoutConstraint.activate([stopEdge, stop.centerYAnchor.constraint(equalTo: sleep.centerYAnchor)])
            footerTop = stop.topAnchor
        }
        let stack = column([heading, hero, extend, codeControls], spacing: compact ? 10 : 23)
        stack.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(stack)
        let center = hero.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor)
        center.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            center,
            stack.topAnchor.constraint(greaterThanOrEqualTo: backdrop.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: footerTop, constant: -10),
            stack.widthAnchor.constraint(equalToConstant: width),
            schedule.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            unlockHint.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            feedback.widthAnchor.constraint(equalToConstant: width),
            feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 15)
        ])
        let pairing = ShieldPairingButton()
        pairing.target = self
        pairing.action = #selector(openShieldPairing)
        pairing.image = NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        pairing.imagePosition = .imageOnly
        pairing.isBordered = false
        pairing.isHidden = latest?.paired != false
        pairing.isEnabled = latest?.inputReady != false && latest?.sleepPending != true
        pairing.refreshAppearance()
        pairing.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(pairing)
        let pairingEdge = isRTL
            ? pairing.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
            : pairing.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
        NSLayoutConstraint.activate([
            pairingEdge,
            pairing.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: margin)
        ])
        pairingButton = pairing
        pairingHost = backdrop

        let pickerWidth = window.frame.width - 2 * margin - 46
        let picker = ShieldAnimationPicker(selected: animation, availableWidth: pickerWidth) { [weak self] choice in
            self?.selectAnimation(choice)
        }
        picker.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(picker)
        let pickerEdge = isRTL
            ? picker.leftAnchor.constraint(equalTo: backdrop.leftAnchor, constant: margin)
            : picker.rightAnchor.constraint(equalTo: backdrop.rightAnchor, constant: -margin)
        NSLayoutConstraint.activate([
            pickerEdge,
            picker.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: margin),
            picker.widthAnchor.constraint(lessThanOrEqualTo: backdrop.widthAnchor, constant: -2 * margin - 46)
        ])
        animationPicker = picker
        input = field
        message = feedback
        countdown = sleepCountdown
        remainingLabel = remaining
        extendButton = extend
        sleepButton = sleep
        updateRemaining()
    }

    private func selectAnimation(_ choice: ShieldAnimation) {
        guard choice != animation else { return }
        animation = choice
        saveAnimation(choice)
        for window in windows {
            (window.contentView as? ShieldBackdrop)?.animation = choice
        }
    }

    func hideShield() {
        gate.stop()
        dismissPairing()
        guard lifecycle.reconcile(blocked: false, displays: []) == .leave else { return }
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        input = nil; message = nil; countdown = nil; extendButton = nil
        sleepButton = nil; remainingLabel = nil
        pairingButton = nil
        pairingHost = nil
        animationPicker = nil
        NSApp.presentationOptions = []
    }

    func showTestPanel() {
        guard DistributionSettings.testControlsEnabled else { return }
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

    func appendDigit(_ digit: String) {
        guard !acting, let field = displayedCode else { return }
        guard digit.count == 1, digit.utf8.allSatisfy({ (48...57).contains($0) }), field.digits.count < 6 else { return }
        field.digits.append(digit)
        if field.digits.count == 6 {
            if let overlay = pairingOverlay { confirmPairing(overlay) }
            else { redeem() }
        }
    }

    @objc func extend() { action(["command": "extend"]) }
    @objc func sleepNow() { action(["command": "sleep_now"]) }
    @objc func testStop() {
        guard DistributionSettings.testControlsEnabled, configuration.mode != "production" else { return }
        action(["command": "test_stop"])
    }

    @objc private func openShieldPairing() {
        guard !acting, !quitting, pairingOverlay == nil, locallyBlocked(),
              latest?.paired == false, pairingButton?.isEnabled == true, let host = pairingHost else { return }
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
                self.pairingButton?.isEnabled = true
                guard let reply, reply.ok, let uri = reply.pairingUri,
                      let lifetime = reply.pairingExpiresIn, lifetime.isFinite, lifetime > 0,
                      let overlay = try? ShieldPairingOverlay(uri: uri, available: host.bounds.size,
                          target: self, close: #selector(self.closeShieldPairing)) else {
                    if reply?.ok == true { self.cancelPairingRequest() }
                    self.showPairingError(reply)
                    return
                }
                self.input?.digits = ""
                overlay.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(overlay, positioned: .above, relativeTo: nil)
                NSLayoutConstraint.activate([
                    overlay.topAnchor.constraint(equalTo: host.topAnchor),
                    overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                    overlay.leftAnchor.constraint(equalTo: host.leftAnchor),
                    overlay.rightAnchor.constraint(equalTo: host.rightAnchor)
                ])
                self.pairingOverlay = overlay
                self.pairingExpiry = received + lifetime
            }
        }
    }

    @objc private func closeShieldPairing() { dismissPairing() }

    private func cancelPairingRequest() {
        network.async { [exchange] in _ = try? exchange(["command": "shield_pair_cancel"]) }
    }

    private func dismissPairing(notify: Bool = true) {
        guard pairingOpening || pairingOverlay != nil else { return }
        pairingOpening = false
        pairingOverlay?.codeDisplay.digits = ""
        pairingOverlay?.removeFromSuperview()
        pairingOverlay = nil
        pairingExpiry = nil
        pairingButton?.isEnabled = latest?.inputReady != false && latest?.sleepPending != true
        if notify { cancelPairingRequest() }
    }

    private func confirmPairing(_ overlay: ShieldPairingOverlay) {
        let code = overlay.codeDisplay.digits
        overlay.codeDisplay.digits = ""
        overlay.closeButton.isEnabled = false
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
                    self.message?.stringValue = L10n.text("pairDone")
                    return
                }
                guard let overlay, self.pairingOverlay === overlay else { return }
                overlay.closeButton.isEnabled = true
                switch reply?.error {
                case "pairing_expired", "pairing_unavailable", "pairing_attempts_exhausted":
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
        case "pairing_invalid_code", "pairing_attempts_exhausted": key = "invalidCode"; value = nil
        case "pairing_rate_limited": key = "retry"; value = String(reply?.retryAfter ?? 1)
        case "pairing_expired": key = "pairCancelled"; value = nil
        case "pairing_busy": key = "pairBusy"; value = nil
        default: key = "pairFailed"; value = nil
        }
        if let overlay = pairingOverlay { overlay.showMessage(key, value: value) }
        else { message?.stringValue = value.map { L10n.text(key, $0) } ?? L10n.text(key) }
    }
    func redeem() {
        guard let code = input?.digits, code.count == 6 else { return }
        input?.digits = ""
        action(["command": "redeem", "code": code])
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
                if let reply = reply, reply.ok {
                    self.apply(reply)
                }
                else if self.shouldQuit() { self.finish() }
                else if object["command"] as? String == "sleep_now" {
                    self.message?.stringValue = L10n.text("sleepFailed")
                }
                else if reply?.error == "extension_used" {
                    self.message?.stringValue = L10n.text("used")
                } else if reply?.error == "rate_limited" {
                    self.message?.stringValue = L10n.text("retry", "300")
                } else if reply?.error == "not_paired" {
                    self.message?.stringValue = L10n.text("notPaired")
                } else if reply != nil {
                    self.message?.stringValue = L10n.text("invalidCode")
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
                backdrop.animation = args.count > 6 ? ShieldAnimation(rawValue: args[6]) ?? .tunnel : .tunnel
                if args.count > 4, let phase = Double(args[4]), (0...3600).contains(phase) {
                    backdrop.tunnel.previewTime = phase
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
