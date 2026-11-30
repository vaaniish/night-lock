import AppKit

/// Exercises real AppKit controls in an unshown window with an in-memory backend.
/// Never calls the shield presentation, keyboard gate, IPC, launchd, or sleep.
enum UIDiagnostics {
    static func reply(_ value: [String: Any]) throws -> Reply {
        try JSONDecoder().decode(Reply.self, from: JSONSerialization.data(withJSONObject: value))
    }

    static func wait(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "UI action did not complete")
    }

    static func buttons(in view: NSView) -> [NSButton] {
        guard !view.isHidden else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    static func view(withID identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        return view.subviews.lazy.compactMap { Self.view(withID: identifier, in: $0) }.first
    }

    static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        AppPreferences.previewAnimation = .radioWaves
        defer { AppPreferences.previewAnimation = nil }
        try dashboardChecks()
        serviceSetupChecks()
        for (locale, _) in AppPreferences.languages {
            AppPreferences.previewLanguage = locale
            scheduleAuthorizationChecks()
            lifecycleSettingsChecks()
            releaseDashboardChecks()
        }
        AppPreferences.previewLanguage = nil
        try pairingChecks()
        try actionButtonMotionChecks()
        try animationChecks()
        try planetInteractionChecks()
        precondition(PermissionRepair.shouldReset(build: "new", previous: "old", capable: false))
        precondition(!PermissionRepair.shouldReset(build: "new", previous: "new", capable: false), "Repair must not erase a fresh permission on retry")
        precondition(!PermissionRepair.shouldReset(build: "new", previous: "old", capable: true))
        precondition(!PermissionRepair.shouldReset(build: "", previous: nil, capable: false))
        let keyboard = KeyboardGate()
        var typed = ""
        var pastes = 0
        keyboard.digit = { typed += $0 }
        keyboard.erase = { typed.removeLast() }
        keyboard.paste = { pastes += 1 }
        for code: Int64 in [18, 83, 36, 76, 12, 117, 127, 51, 29] { keyboard.handleKeyDown(code: code, flags: []) }
        keyboard.handleKeyDown(code: 19, flags: [.maskCommand])
        precondition(typed == "10", "Only number keys and Backspace should affect the code")
        for flags: CGEventFlags in [[], .maskCommand, .maskAlternate, [.maskControl, .maskShift],
                                    [.maskControl, .maskAlternate], [.maskControl, .maskCommand]] {
            keyboard.handleKeyDown(code: 9, flags: flags)
        }
        keyboard.handleKeyDown(code: 8, flags: .maskControl)
        keyboard.handleKeyDown(code: 9, flags: .maskControl, isRepeat: true)
        precondition(pastes == 0)
        keyboard.handleKeyDown(code: 9, flags: .maskControl)
        precondition(pastes == 1 && typed == "10", "Ctrl+V alone must request a code paste")
        precondition(ShieldDesign.remaining(until: 3724.3, now: 100) == "01:00:25")
        precondition(ShieldDesign.remaining(until: 100, now: 100) == "00:00:00")
        precondition(ShieldDesign.remaining(until: nil, now: 100) == "––:––:––")
        let pointer = KeyboardGate()
        pointer.pointerAllowed = { $0.x >= 10 && $0.x <= 50 }
        precondition(!pointer.allowsPointer(.leftMouseDown, at: .zero))
        precondition(!pointer.allowsPointer(.leftMouseUp, at: .zero))
        precondition(pointer.allowsPointer(.leftMouseDown, at: CGPoint(x: 20, y: 0)))
        precondition(pointer.allowsPointer(.leftMouseDragged, at: CGPoint(x: 100, y: 0)))
        precondition(pointer.allowsPointer(.leftMouseUp, at: CGPoint(x: 100, y: 0)))
        precondition(!pointer.allowsPointer(.rightMouseDown, at: CGPoint(x: 20, y: 0)))
        precondition(!pointer.allowsPointer(.scrollWheel, at: CGPoint(x: 20, y: 0)))
        pointer.stop()
        precondition(!pointer.allowsPointer(.leftMouseUp, at: CGPoint(x: 20, y: 0)))
        for command in ["extend", "test_stop", "redeem", "sleep_now"] {
            var config = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
                endMinute: 480, timeZone: "Europe/Moscow", mode: "shield",
                testUntil: Date().timeIntervalSince1970 + 60, generation: "offscreen-ui-check")
            config.testSleepEnabled = false
            let lock = NSLock()
            var sent: [String: Any] = [:]
            var terminated = false
            var openedDashboard = false
            let agent = Agent(configuration: config, exchange: { value in
                lock.lock(); sent = value; lock.unlock()
                if command == "extend" {
                    return try reply(["ok": true, "blocked": false, "paused": false,
                        "allowedUntil": Date().timeIntervalSince1970 + 900, "extensionAvailable": false])
                }
                if command == "sleep_now" {
                    return try reply(["ok": true, "blocked": true, "paused": false, "sleepPending": true])
                }
                if command == "redeem" {
                    return try reply(["ok": true, "paused": true, "blocked": false, "redeemed": true])
                }
                return try reply(["ok": true, "paused": true])
            }, terminate: { terminated = true }, openDashboard: { openedDashboard = true })
            agent.latest = try reply(["ok": true, "paired": true, "extensionAvailable": true])
            let window = ShieldWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                styleMask: .borderless, backing: .buffered, defer: false)
            agent.buildContent(window)
            precondition(agent.countdown?.superview == nil)
            agent.updateRemaining(at: config.testUntil - 54.25)
            precondition(agent.remainingLabel?.stringValue == "00:00:55")
            let content = window.contentView!
            content.layoutSubtreeIfNeeded()
            let controls = buttons(in: content)
            precondition(controls.count == 6 && controls.contains { $0 === agent.pairingButton })
            precondition(controls.contains { $0.identifier?.rawValue == "l10n.accent" })
            for button in controls {
                let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: content)
                let hit = content.hitTest(center)
                precondition(hit === button || hit?.isDescendant(of: button) == true,
                             "A shield button is covered or outside the content")
            }
            if command == "redeem" {
                for digit in "12345" { agent.appendDigit(String(digit)) }
                agent.appendDigit("q")
                precondition(agent.input?.digits == "12345" && !agent.acting)
                agent.appendDigit("6")
            } else {
                let key = command == "extend" ? "minutes" : command == "sleep_now" ? "sleepNow" : "cancelTest"
                let title = L10n.text(key)
                let button = controls.first { $0.title == title }!
                precondition(button.isEnabled)
                button.performClick(nil)
            }
            wait { !agent.acting }
            lock.lock(); let value = sent; lock.unlock()
            precondition(value["command"] as? String == command)
            if command == "redeem" { precondition(value["code"] as? String == "123456") }
            if command == "sleep_now" {
                precondition(agent.sleepButton?.isEnabled == false && agent.extendButton?.isEnabled == false)
                precondition(agent.message?.stringValue == L10n.text("goingToSleep"))
            }
            precondition(terminated == (command == "test_stop" || command == "redeem"))
            precondition(openedDashboard == (command == "redeem"))
            precondition(!agent.gate.enabled && !window.isVisible)
        }
        try productionRedemptionChecks()
        print("PASS: offscreen countdown, numeric input, extension, full stop and sleep action; no power commands executed")
    }

    static func lifecycleSettingsChecks() {
        let dashboard = DashboardController()
        let window = dashboard.makeWindow()
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        precondition(!buttons(in: content).contains { $0.toolTip == L10n.text("lifecycleSettings") },
                     "Settings must be opened from the macOS menu bar")
        let appMenu = DashboardController.makeMainMenu(accessTarget: dashboard).items[0].submenu!
        let quits = appMenu.items.filter { $0.keyEquivalent == "q" }
        precondition(quits.count == 1 && quits[0].keyEquivalentModifierMask == [.command] &&
                     quits[0].action == #selector(DashboardController.quitRequested))
        let settingsItem = appMenu.items.first { $0.keyEquivalent == "," }
        precondition(settingsItem?.target === dashboard && settingsItem?.keyEquivalentModifierMask == [.command] &&
                     settingsItem?.action == #selector(DashboardController.showLifecycleSettings))

        var autoStart: Bool? = false
        var autoStartCommands: [String] = []
        var finishAutoStart: ((DashboardController.ScheduleOutcome) -> Void)?
        dashboard.readServiceAutoStart = { autoStart }
        dashboard.runScheduleHelper = { command, completion in
            autoStartCommands.append(command)
            finishAutoStart = completion
        }
        let settings = dashboard.prepareSettingsWindow()
        precondition(settings !== window && settings === dashboard.prepareSettingsWindow() && settings.sheetParent == nil)
        precondition(settings.title == L10n.text("lifecycleSettings") && settings.styleMask.contains([.titled, .closable]))
        let preferences = settings.contentViewController as! LifecycleSettingsViewController
        let view = preferences.view
        view.layoutSubtreeIfNeeded()
        let login = self.view(withID: "l10n.openAtLogin", in: view) as! NSButton
        let mode = self.view(withID: "l10n.quitBehavior", in: view) as! NSPopUpButton
        precondition(login.state == .off && mode.numberOfItems == 2)
        precondition(view.window === settings && view.bounds.contains(login.convert(login.bounds, to: view)))
        let initialHeight = settings.frame.height
        login.performClick(nil)
        login.performClick(nil)
        precondition(!login.isEnabled && autoStartCommands == ["service-autostart --enable"])
        preferences.refreshAutoStart()
        precondition(!login.isEnabled)
        finishAutoStart?(.canceled)
        precondition(login.isEnabled && login.state == .off && !dashboard.busy)
        login.performClick(nil)
        finishAutoStart?(.failed)
        view.layoutSubtreeIfNeeded()
        let failure = self.view(withID: "l10n.openAtLoginFailed", in: view)!
        precondition(login.state == .off && !failure.isHidden && settings.frame.height > initialHeight)
        login.performClick(nil)
        autoStart = true
        finishAutoStart?(.saved)
        precondition(login.state == .on && failure.isHidden && abs(settings.frame.height - initialHeight) <= 1,
                     "Settings window did not return to its compact height in \(AppPreferences.language): \(settings.frame.height) vs \(initialHeight)")
        login.performClick(nil)
        precondition(autoStartCommands.last == "service-autostart --disable")
        autoStart = false
        finishAutoStart?(.saved)
        precondition(login.isEnabled && login.state == .off)
        autoStart = nil
        preferences.refreshAutoStart()
        precondition(!login.isEnabled)

        var terminations = 0
        var keepService = true
        var commands: [String] = []
        var finishStop: ((DashboardController.ScheduleOutcome) -> Void)?
        dashboard.terminateDashboard = { terminations += 1 }
        dashboard.keepServiceOnQuit = { keepService }
        dashboard.readRuntime = { Marker(paused: false, generation: "test", mode: "production", testUntil: 0) }
        dashboard.runScheduleHelper = { command, completion in commands.append(command); finishStop = completion }
        dashboard.quitRequested()
        precondition(terminations == 1 && commands.isEmpty)
        keepService = false
        dashboard.quitRequested()
        dashboard.quitRequested()
        precondition(terminations == 1 && commands == ["stop --target-uid \(getuid()) --json"])
        finishStop?(.canceled)
        precondition(terminations == 1 && !dashboard.busy)
        dashboard.quitRequested()
        finishStop?(.failed)
        precondition(terminations == 1 && dashboard.feedback.stringValue == L10n.text("quitStopFailed"))
        dashboard.quitRequested()
        finishStop?(.saved)
        precondition(terminations == 2)
    }

    static func serviceSetupChecks() {
        precondition(ServiceBootstrap.isInApplications(URL(fileURLWithPath: "/Applications/NightLock.app")))
        precondition(!ServiceBootstrap.isInApplications(URL(fileURLWithPath: "/Volumes/NightLock/NightLock.app")))
        let process = Process()
        let signature = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--display", "--verbose=4", Bundle.main.bundleURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = signature
        do { try process.run() } catch { preconditionFailure("Could not read the app code signature") }
        let details = String(decoding: signature.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, let hash = ServiceBootstrap.runningCodeHash() else {
            preconditionFailure("The running app must have a valid code signature")
        }
        precondition(details.split(separator: "\n").contains("CDHash=\(hash)"),
                     "The running process code hash must match the signed bundle")
        precondition(ServiceBootstrap.outcome(from: Data("{\"ok\":true,\"action\":\"updated\"}".utf8)) == .completed)
        precondition(ServiceBootstrap.outcome(from: Data("{\"ok\":false,\"error\":\"pause_required\"}".utf8)) == .pauseRequired)
        precondition(ServiceBootstrap.outcome(from: Data("{\"ok\":true}".utf8)) == .failed)

        let dashboard = DashboardController()
        dashboard.window = dashboard.makeWindow()
        dashboard.readRuntime = { nil }
        var requirement = ServiceBootstrap.Requirement.moveToApplications
        var prompts: [ServiceBootstrap.Requirement] = []
        var issues: [DashboardController.ServiceSetupIssue] = []
        var finishSetup: ((ServiceBootstrap.Outcome) -> Void)?
        var finishSheet: ((Bool) -> Void)?
        var finishStop: ((DashboardController.ScheduleOutcome) -> Void)?
        var checks = 0
        dashboard.readServiceSetupRequirement = { requirement }
        dashboard.runServiceSetup = { needed, completion in
            prompts.append(needed)
            finishSetup = completion
        }
        dashboard.presentServiceSetupSheet = { _, issue, completion in
            issues.append(issue)
            finishSheet = completion
        }
        dashboard.runScheduleHelper = { command, completion in
            precondition(command == "stop --target-uid \(getuid()) --json")
            finishStop = completion
        }
        dashboard.runPermissionHelper = { command, completion in
            precondition(command == "check-permissions")
            checks += 1
            completion(0)
        }

        dashboard.beginServiceSetupOnOpen()
        dashboard.beginServiceSetupOnOpen()
        precondition(issues == [.moveToApplications] && prompts.isEmpty && checks == 0)
        finishSheet?(false)
        requirement = .install
        dashboard.configureService()
        dashboard.configureService()
        dashboard.configureAccess()
        precondition(prompts == [.install] && checks == 0 && !dashboard.save.isEnabled && dashboard.busy)
        finishSetup?(.canceled)
        precondition(issues == [.moveToApplications, .canceled] && !dashboard.accessReady)
        finishSheet?(true)
        precondition(prompts == [.install, .install])
        finishSetup?(.failed)
        precondition(issues.last == .failed)
        finishSheet?(false)

        requirement = .update
        dashboard.configureService()
        finishSetup?(.pauseRequired)
        precondition(issues.last == .pauseRequired && finishStop == nil)
        finishSheet?(true)
        dashboard.configureService()
        precondition(finishStop != nil && dashboard.busy && prompts == [.install, .install, .update])
        finishStop?(.saved)
        precondition(prompts == [.install, .install, .update, .update])
        requirement = .ready
        finishSetup?(.completed)
        precondition(checks == 1 && dashboard.accessReady && dashboard.save.isEnabled && !dashboard.busy)

        let existing = DashboardController()
        existing.window = existing.makeWindow()
        existing.readServiceSetupRequirement = { .ready }
        existing.runServiceSetup = { _, _ in preconditionFailure("Current services must not request authorization") }
        existing.runPermissionHelper = dashboard.runPermissionHelper
        existing.beginServiceSetupOnOpen()
        existing.beginServiceSetupOnOpen()
        precondition(checks == 2 && existing.accessReady && existing.save.isEnabled)
        print("PASS: service setup location, single authorization, retry, pause and existing permissions")
    }

    static func productionRedemptionChecks() throws {
        let configuration = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
            endMinute: 480, timeZone: "auto", mode: "production", testUntil: 0, generation: "test")
        var events: [String] = []
        var response = try reply(["ok": false, "error": "invalid_or_used_code"])
        let agent = Agent(configuration: configuration, exchange: { _ in response },
                          terminate: { events.append("exit") }, openDashboard: { events.append("dashboard") })
        agent.readRuntime = { nil }
        agent.latest = try reply(["ok": true, "blocked": true, "paired": true])
        agent.action(["command": "redeem", "code": "123456"])
        wait { !agent.acting }
        precondition(events.isEmpty && agent.locallyBlocked() && !agent.quitting)
        response = try reply(["ok": true, "blocked": false, "paused": false, "redeemed": true])
        agent.action(["command": "redeem", "code": "123457"])
        wait { !agent.acting }
        precondition(events == ["dashboard", "exit"] && !agent.locallyBlocked() && agent.quitting)

        events.removeAll()
        let expiry = Agent(configuration: configuration, terminate: { events.append("exit") },
                           openDashboard: { events.append("dashboard") })
        expiry.apply(try reply(["ok": true, "blocked": true, "paused": false]))
        precondition(events.isEmpty)
        expiry.apply(try reply(["ok": true, "blocked": false, "paused": false]))
        precondition(events == ["exit"], "An expired interval must release the GUI without opening the dashboard")

        events.removeAll()
        let offline = Agent(configuration: configuration, terminate: { events.append("exit") },
                            openDashboard: { preconditionFailure("Expiry must not open the dashboard") })
        offline.readRuntime = { Marker(paused: false, generation: configuration.generation, mode: "production", testUntil: 0) }
        let deadline = Date().timeIntervalSince1970 + 60
        offline.apply(try reply(["ok": true, "blocked": true, "periodEnd": deadline]))
        offline.handleStatusReply(nil, at: deadline - 1)
        precondition(offline.locallyBlocked() && events.isEmpty)
        let laterDeadline = deadline + 60
        offline.handleStatusReply(try reply(["ok": true, "blocked": true, "periodEnd": laterDeadline]), at: deadline)
        offline.handleStatusReply(nil, at: deadline)
        precondition(offline.locallyBlocked() && events.isEmpty)
        offline.handleStatusReply(nil, at: laterDeadline)
        offline.handleStatusReply(nil, at: laterDeadline + 1)
        precondition(events == ["exit"] && offline.quitting, "An offline shield must release input by its last confirmed deadline")
    }

    static func releaseDashboardChecks() {
        let dashboard = DashboardController()
        dashboard.window = dashboard.makeWindow()
        dashboard.canShowScheduleResult = { _ in true }
        dashboard.readRuntime = { nil }
        let deadline = Date().timeIntervalSince1970 + 600
        let result = DashboardController.scheduleOutcome(status: 0,
            output: Data("{\"ok\":false,\"deferredUntil\":\(deadline)}".utf8), error: Data())
        precondition(result == .deferredUntil(deadline))
        dashboard.finishScheduleAction(result, applyingSchedule: false)
        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: deadline))
        let clock = L10n.clock(time.hour! * 60 + time.minute!)
        precondition(dashboard.startNowButton.actionState == .idle && !dashboard.feedback.isHidden &&
                     dashboard.feedback.stringValue == L10n.text("startDeferredUntil", clock))
        dashboard.showFeedback("quitStopFailed")

        dashboard.readRuntime = { Marker(paused: true, generation: "test", mode: "production", testUntil: 0,
                                          reason: "filter_unavailable") }
        dashboard.refreshStatus()
        precondition(dashboard.feedback.stringValue == L10n.text("technicalFilterPause"))
        dashboard.readRuntime = { nil }
        dashboard.refreshStatus()
        precondition(dashboard.feedback.isHidden)

        let appMenu = DashboardController.makeMainMenu(accessTarget: dashboard).items[0].submenu!
        precondition(appMenu.item(withTitle: L10n.text("uninstallMenu"))?.action == #selector(DashboardController.requestUninstall))
        var decisions: ((Bool) -> Void)?
        var commands: [String] = []
        var complete: ((DashboardController.ScheduleOutcome) -> Void)?
        var terminated = false
        dashboard.presentUninstallSheet = { _, callback in decisions = callback }
        dashboard.runScheduleHelper = { command, callback in commands.append(command); complete = callback }
        dashboard.terminateDashboard = { terminated = true }
        dashboard.requestUninstall()
        decisions?(false)
        precondition(commands.isEmpty && !terminated && !dashboard.busy)
        dashboard.requestUninstall()
        decisions?(true)
        dashboard.requestUninstall()
        precondition(commands == ["uninstall --target-uid \(getuid()) --json"] && dashboard.busy)
        precondition(!dashboard.windowShouldClose(dashboard.window!) &&
                     dashboard.applicationShouldTerminate(NSApp) == .terminateCancel)
        complete?(.canceled)
        precondition(!terminated && !dashboard.busy && dashboard.feedback.isHidden)
        dashboard.requestUninstall()
        decisions?(true)
        complete?(.failed)
        precondition(!terminated && dashboard.feedback.stringValue == L10n.text("uninstallFailed"))
        dashboard.requestUninstall()
        decisions?(true)
        complete?(.saved)
        precondition(terminated && !dashboard.busy)
    }

    static func actionButtonMotionChecks() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 52),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let button = NightActionButton(title: "Apply", target: nil, action: nil)
        button.frame = NSRect(x: 12, y: 8, width: 136, height: 36)
        window.contentView!.addSubview(button)

        func sample() throws -> (NSColor, Data) {
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else {
                throw LocalError.response
            }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            guard let color = bitmap.colorAt(x: 18, y: 18),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw LocalError.response
            }
            return (color, png)
        }

        let (idle, _) = try sample()
        button.actionState = .working
        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
        let (entering, _) = try sample()
        RunLoop.main.run(until: Date().addingTimeInterval(0.30))
        let (working, firstFrame) = try sample()
        precondition(entering != idle && entering != working, "The working state must fade in")

        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
        let (stillWorking, secondFrame) = try sample()
        precondition(stillWorking == working && firstFrame != secondFrame, "The waiting indicator must rotate")

        button.actionState = .idle
        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
        let (leaving, _) = try sample()
        precondition(leaving != working && leaving != idle, "The working state must fade out")
        RunLoop.main.run(until: Date().addingTimeInterval(0.30))
        let (restored, _) = try sample()
        precondition(restored == idle && !window.isVisible)
        print("PASS: button state fades, running spinner, and restored idle appearance")
    }

    static func animationChecks() throws {
        precondition(ShieldAnimation.allCases.count == 4)
        let artBounds = CGRect(x: 0, y: 0, width: 480, height: 360)
        func drawArt(_ animation: ShieldAnimation, controls: [CGRect]) -> Data {
            let context = CGContext(data: nil, width: Int(artBounds.width), height: Int(artBounds.height),
                bitsPerComponent: 8, bytesPerRow: Int(artBounds.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.clear(artBounds)
            ASCIIAnimations.draw(animation, elapsed: 9, in: artBounds, quietRect: .zero, controls: controls,
                                 context: context)
            return Data(bytes: context.data!, count: context.bytesPerRow * context.height)
        }
        for animation in ShieldAnimation.allCases {
            let unobstructed = drawArt(animation, controls: [])
            let withControls = drawArt(animation, controls: [artBounds])
            precondition(unobstructed.contains { $0 != 0 }, "The test frame must draw visible art")
            precondition((unobstructed == withControls) == (animation == .earth),
                         "Only Solar System art should ignore button cutouts")
        }
        for name in ["galaxy", "blackHole", "planet", "tunnel", "starfield"] {
            precondition(ShieldAnimation(rawValue: name) == nil)
        }
        precondition(InterfaceAccent.allCases.count == 12)
        for accent in InterfaceAccent.allCases {
            for animation in ShieldAnimation.allCases where animation != .earth {
                let palette = ASCIIAnimations.colors(for: animation, accent: accent)
                precondition(palette.count == ASCIIInk.allCases.count && palette.allSatisfy { $0 == accent.color },
                             "\(animation.rawValue) must use only the selected accent hue")
            }
            let solar = ASCIIAnimations.colors(for: .earth, accent: accent)
            precondition(solar.count == ASCIIInk.allCases.count)
            func color(_ ink: ASCIIInk) -> NSColor {
                solar[ink.rawValue].usingColorSpace(.sRGB)!
            }
            precondition(solar[ASCIIInk.accent.rawValue] == accent.color)
            let sun = color(.solarGold)
            let land = color(.green)
            let ocean = color(.blue)
            let mars = color(.rose)
            let star = color(.blueStarlight)
            precondition(sun.redComponent > sun.greenComponent && sun.greenComponent > sun.blueComponent)
            precondition(land.greenComponent > max(land.redComponent, land.blueComponent))
            precondition(ocean.blueComponent > max(ocean.redComponent, ocean.greenComponent))
            precondition(mars.redComponent > max(mars.greenComponent, mars.blueComponent))
            precondition(star.blueComponent > star.greenComponent && star.greenComponent > star.redComponent)
        }
        let blueSun = ASCIIAnimations.colors(for: .earth, accent: .blue)[ASCIIInk.solarGold.rawValue].usingColorSpace(.sRGB)!
        let coralSun = ASCIIAnimations.colors(for: .earth, accent: .coral)[ASCIIInk.solarGold.rawValue].usingColorSpace(.sRGB)!
        precondition(blueSun.redComponent > 0.9 && (0.7...0.88).contains(blueSun.greenComponent) &&
                     (0.44...0.68).contains(blueSun.blueComponent), "Pastel blue needs a soft, warm Sun")
        precondition(blueSun != coralSun && abs(blueSun.redComponent - coralSun.redComponent) < 0.1,
                     "Solar colors must respond subtly to the selected accent")
        let previousAccent = AppPreferences.previewAccent
        let previousLanguage = AppPreferences.previewLanguage
        defer {
            AppPreferences.previewAccent = previousAccent
            AppPreferences.previewLanguage = previousLanguage
        }
        for (language, _) in AppPreferences.languages {
            precondition(L10n.catalog[language]?["accent"] != nil)
            for accent in InterfaceAccent.allCases {
                precondition(L10n.catalog[language]?[accent.labelKey] != nil)
            }
        }
        for (index, locale) in AppPreferences.languages.enumerated() {
            let language = locale.0
            AppPreferences.previewLanguage = language
            AppPreferences.previewAccent = .mint
            let config = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
                endMinute: 480, timeZone: "Etc/GMT-3", mode: "production", testUntil: 0,
                generation: "animation-check")
            var savedAnimations: [ShieldAnimation] = []
            var savedAccents: [InterfaceAccent] = []
            let agent = Agent(configuration: config, exchange: { _ in
                preconditionFailure("Changing the shield appearance must not contact the lock service")
            }, saveAnimation: { savedAnimations.append($0) }, saveAccent: { choice in
                savedAccents.append(choice)
                AppPreferences.previewAccent = choice
            })
            let rect = index.isMultiple(of: 2)
                ? NSRect(x: 0, y: 0, width: 390, height: 844)
                : NSRect(x: 0, y: 0, width: 700, height: 500)
            let window = ShieldWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            let other = ShieldWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            let secondary = ShieldBackdrop()
            other.contentView = secondary
            agent.windows = [window, other]
            agent.latest = try reply(["ok": true, "paired": true, "extensionAvailable": true, "blocked": true])
            agent.buildContent(window)
            let shield = window.contentView as! ShieldBackdrop
            secondary.animation = shield.animation
            agent.input?.digits = "12"
            let timer = agent.remainingLabel!
            let countdown = "88:88:88"
            timer.stringValue = countdown
            shield.layoutSubtreeIfNeeded()
            let timerFrame = timer.convert(timer.bounds, to: shield)
            let timerTextWidth = (countdown as NSString).size(withAttributes: [.font: timer.font!]).width
            precondition(shield.bounds.contains(timerFrame) && timerFrame.width + 1 >= timerTextWidth,
                         "The timer must fit the \(language) shield")
            let input = agent.input!
            precondition(shield.quietArtRect.contains(timerFrame) &&
                         shield.quietArtRect.contains(input.convert(input.bounds, to: shield)) &&
                         abs(shield.quietArtRect.midX - shield.bounds.midX) < 1 &&
                         abs(shield.quietArtRect.midY - shield.bounds.midY) < 1,
                         "The animation must leave the centered timer and code area clear in \(language)")
            let toggle = buttons(in: shield).first { $0.identifier?.rawValue == "l10n.shieldAnimations" }!
            let accentToggle = buttons(in: shield).first { $0.identifier?.rawValue == "l10n.accent" }!
            precondition(accentToggle.accessibilityLabel() == L10n.text("accent"))
            precondition(rect.width < 500 ? accentToggle.imagePosition == .imageOnly && accentToggle.title.isEmpty
                         : accentToggle.imagePosition == (AppPreferences.isRTL ? .imageRight : .imageLeft))
            precondition((accentToggle.accessibilityValue() as? String) == L10n.text(InterfaceAccent.mint.labelKey))

            func checkPointer(_ button: NSButton, control: String) {
                let frame = button.convert(button.bounds, to: shield)
                precondition(shield.bounds.contains(frame) && !frame.isEmpty, "\(control) is outside the \(language) shield")
                let center = NSPoint(x: frame.midX, y: frame.midY)
                let hit = shield.hitTest(center)
                let screenPoint = window.convertPoint(toScreen: shield.convert(center, to: nil))
                precondition((hit === button || hit?.isDescendant(of: button) == true) &&
                             Agent.allowsPointer(in: window, at: screenPoint), "Pointer cannot reach \(control) in \(language)")
            }

            func options(withPrefix prefix: String) -> [NSButton] {
                buttons(in: shield).filter { $0.identifier?.rawValue.hasPrefix(prefix) == true }
            }

            checkPointer(toggle, control: "Animation picker")
            checkPointer(accentToggle, control: "Accent picker")
            let selections = ShieldAnimation.allCases.filter { $0 != shield.animation }
            for choice in selections {
                toggle.performClick(nil)
                shield.layoutSubtreeIfNeeded()
                let sceneButtons = options(withPrefix: "l10n.animation-")
                precondition(sceneButtons.count == ShieldAnimation.allCases.count)
                let button = sceneButtons.first { $0.identifier?.rawValue == "l10n.\(choice.labelKey)" }!
                checkPointer(button, control: choice.labelKey)
                button.performClick(nil)
                precondition(shield.animation == choice && secondary.animation == choice)
                precondition(agent.input?.digits == "12" && !agent.acting)
                precondition(agent.remainingLabel?.stringValue == countdown && agent.extendButton?.isEnabled == true)
                precondition(options(withPrefix: "l10n.animation-").isEmpty)
            }
            precondition(savedAnimations == selections)

            toggle.performClick(nil)
            precondition(!options(withPrefix: "l10n.animation-").isEmpty)
            accentToggle.performClick(nil)
            shield.layoutSubtreeIfNeeded()
            precondition(options(withPrefix: "l10n.animation-").isEmpty)
            let swatches = options(withPrefix: "l10n.accent-")
            precondition(swatches.count == InterfaceAccent.allCases.count)
            for choice in InterfaceAccent.allCases {
                let swatch = swatches.first { $0.identifier?.rawValue == "l10n.\(choice.labelKey)" }!
                precondition(swatch.image != nil && swatch.imagePosition == .imageOnly && swatch.title.isEmpty &&
                             swatch.accessibilityLabel() == L10n.text(choice.labelKey))
                checkPointer(swatch, control: choice.labelKey)
            }
            toggle.performClick(nil)
            precondition(options(withPrefix: "l10n.accent-").isEmpty &&
                         options(withPrefix: "l10n.animation-").count == ShieldAnimation.allCases.count)
            toggle.performClick(nil)

            let alternatives = InterfaceAccent.allCases.filter { $0 != .mint }
            let accents = index == 0 ? alternatives + [.mint] : [alternatives[index % alternatives.count]]
            let selectedAnimation = shield.animation
            for choice in accents {
                accentToggle.performClick(nil)
                shield.layoutSubtreeIfNeeded()
                let swatch = options(withPrefix: "l10n.accent-").first { $0.identifier?.rawValue == "l10n.\(choice.labelKey)" }!
                shield.art.needsDisplay = false
                secondary.art.needsDisplay = false
                swatch.performClick(nil)
                precondition(AppPreferences.accent == choice && timer.textColor == choice.color)
                precondition((accentToggle.accessibilityValue() as? String) == L10n.text(choice.labelKey))
                precondition(shield.art.needsDisplay && secondary.art.needsDisplay,
                             "The primary and secondary displays must redraw with the new accent")
                precondition(shield.animation == selectedAnimation && secondary.animation == selectedAnimation)
                precondition(agent.input?.digits == "12" && agent.locallyBlocked() && !agent.acting && !agent.quitting)
                precondition(agent.remainingLabel?.stringValue == countdown && agent.extendButton?.isEnabled == true)
                precondition(options(withPrefix: "l10n.accent-").isEmpty)
            }
            precondition(savedAccents == accents)
            precondition(!agent.gate.enabled && !window.isVisible && !other.isVisible)
        }
        print("PASS: shield animations and accents are clickable, update both displays, and save without changing the lock")
    }

    static func planetInteractionChecks() throws {
        let previousAnimation = AppPreferences.previewAnimation
        AppPreferences.previewAnimation = .earth
        defer { AppPreferences.previewAnimation = previousAnimation }
        let planetIDs = ASCIIPlanetaryMotion.Planet.allCases.map { "solarPlanet-\($0.rawValue)" }
        for (language, _) in AppPreferences.languages {
            for key in planetIDs + ["solarClosePlanet", "animation-earth"] {
                precondition(L10n.catalog[language]?[key] != nil)
            }
        }
        for size in [NSSize(width: 390, height: 844), NSSize(width: 700, height: 500),
                     NSSize(width: 1440, height: 900), NSSize(width: 2560, height: 1440)] {
            let bounds = NSRect(origin: .zero, size: size)
            let inner = ASCIIPlanetaryMotion.orbitPlacements(for: .mercury, in: bounds)
            let outer = ASCIIPlanetaryMotion.orbitPlacements(for: .venus, in: bounds)
            precondition(inner.count > 100 && outer.count > 100)
            let separation = inner.reduce(CGFloat.infinity) { distance, mercury in
                outer.reduce(distance) { minimum, venus in
                    min(minimum, hypot(mercury.center.x - venus.center.x, mercury.center.y - venus.center.y)
                        - mercury.radius - venus.radius)
                }
            }
            precondition(separation >= max(4, min(size.width, size.height) * 0.008),
                         "The complete Mercury and Venus paths must leave room between their visible disks")
        }
        var camera = SolarCamera()
        camera.focus(.earth, at: 0, animated: true)
        precondition(camera.isMoving)
        camera.advance(to: SolarCamera.duration / 4)
        precondition(abs(camera.progress - 0.103515625) < 0.001, "Camera should ease into motion")
        camera.advance(to: SolarCamera.duration / 2)
        precondition(camera.planet == .earth && abs(camera.progress - 0.5) < 0.001)
        camera.focus(nil, at: SolarCamera.duration / 2, animated: true)
        precondition(camera.planet == .earth && abs(camera.progress - 0.5) < 0.001,
                     "Reversing the camera must preserve its current scale")
        camera.advance(to: SolarCamera.duration * 2)
        precondition(camera.planet == nil && camera.progress == 0 && !camera.isMoving)
        let artBounds = CGRect(x: -1.6, y: -1, width: 3.2, height: 2)
        func detailFrame(_ planet: ASCIIPlanetaryMotion.Planet, at elapsed: Double) -> [CGPoint] {
            let disk = ASCIIPlanetaryMotion.cameraPlacement(for: planet, elapsed: elapsed, progress: 1, in: artBounds)!
            var surrounding: [CGPoint] = []
            func record(_ x: Double, _ y: Double, _ mark: Character, _ opacity: Double, _ ink: ASCIIInk) {
                let isFeature = planet == .saturn ? ink == .gold : ink == .cream && !".+'".contains(mark)
                if isFeature && opacity > 0.08 && hypot(x - disk.center.x, y - disk.center.y) > disk.radius * 1.18 {
                    surrounding.append(CGPoint(x: x, y: y))
                }
            }
            let canvas = ASCIICanvas(halfWidth: 1.6, halfHeight: 1, quietHalfWidth: 0, quietHalfHeight: 0,
                columnStep: 0.018, rowStep: 0.028, trace: { _, _, _ in
                    preconditionFailure("Close-ups must omit satellite and ring guide lines")
                }, finePlot: record, plot: record)
            ASCIIPlanetaryMotion.solarSystem(elapsed, in: canvas, focusedPlanet: planet)
            return surrounding
        }
        for planet in [ASCIIPlanetaryMotion.Planet.earth, .saturn] {
            let early = detailFrame(planet, at: 7)
            let late = detailFrame(planet, at: 8)
            precondition(!early.isEmpty && !late.isEmpty && early != late,
                         "Close-up moons and ring particles must remain visible and move")
        }
        let configuration = Configuration(version: 2, targetUID: getuid(), startMinute: 960,
            endMinute: 1020, timeZone: "Etc/GMT-3", mode: "production", testUntil: 0,
            generation: "solar-system-preview-check")
        let agent = Agent(configuration: configuration, exchange: { _ in
            preconditionFailure("Planet detail must not access the daemon")
        })
        agent.latest = try reply(["ok": true, "paired": true, "inputReady": true, "blocked": true,
                                 "extensionAvailable": true, "automaticSleep": false, "periodEnd": 2_000])
        let rect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = ShieldWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        agent.windows = [window]
        agent.buildContent(window)
        let shield = window.contentView as! ShieldBackdrop
        shield.layoutSubtreeIfNeeded()
        shield.art.previewTime = 0
        let firstFrame = shield.planetPlacements
        precondition(shield.animation == .earth && firstFrame.count == planetIDs.count)
        shield.art.previewTime = 11
        let movingFrame = shield.planetPlacements
        precondition(firstFrame.map(\.center) != movingFrame.map(\.center))
        precondition(movingFrame.allSatisfy { shield.bounds.contains($0.center) })

        func allowed(_ button: NSButton) -> Bool {
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            return Agent.allowsPointer(in: window, at: window.convertPoint(toScreen: center))
        }

        let planetButtons = buttons(in: shield).filter { $0.identifier?.rawValue.hasPrefix("l10n.solarPlanet-") == true }
        precondition(!planetButtons.isEmpty)
        guard let selected = planetButtons.first(where: allowed) else {
            preconditionFailure("The shield must allow clicking a planet at its rendered position")
        }
        agent.updateRemaining(at: 1000)
        agent.appendDigit("4")
        selected.performClick(nil)
        shield.layoutSubtreeIfNeeded()
        guard let focus = shield.planetPlacements.first else { preconditionFailure("The enlarged planet must remain clickable") }
        precondition(shield.focusedPlanet == focus.planet && shield.planetPlacements.count == 1)
        precondition(agent.remainingLabel?.stringValue == "00:16:40" && agent.countdown?.isHidden == true)
        agent.appendDigit("2")
        precondition(agent.input?.digits == "42" && !agent.acting && !agent.quitting)
        precondition(view(withID: "l10n.solarClosePlanet", in: shield) == nil && allowed(selected))
        let target = selected.convert(NSPoint(x: selected.bounds.midX, y: selected.bounds.midY), to: shield)
        precondition(hypot(target.x - focus.center.x, target.y - focus.center.y) < 1,
                     "The click target must follow the enlarged disk")
        selected.performClick(nil)
        precondition(shield.focusedPlanet == nil && agent.input?.digits == "42")
        precondition(shield.planetPlacements.count == movingFrame.count && !window.isVisible && !agent.gate.enabled)
        print("PASS: moving native planet targets, reversible focus by clicking the same disk, and usable timer and code")
    }

    static func pairingChecks() throws {
        let dummy = "otpauth://totp/NightLock%3ATest?secret=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&issuer=NightLock"
        var submitted: [String?] = []
        let qr = QRWindow(confirm: true) { submitted.append($0) }
        let window = try qr.makeWindow(uri: dummy)
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        precondition(buttons(in: content).count == 2 && !qr.confirmation.isEnabled)
        qr.field.stringValue = "abc123"
        qr.submit()
        precondition(submitted.isEmpty)
        qr.field.stringValue = "012345"
        qr.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        precondition(qr.confirmation.isEnabled)
        qr.confirmation.performClick(nil)
        precondition(submitted == ["012345"] && qr.field.stringValue.isEmpty)
        qr.close()
        precondition(submitted.count == 2 && submitted[1] == nil)
        precondition(PairingSetup.resultKey(status: 0, output: "pair_success\n", error: "") == "pairDone")
        precondition(PairingSetup.resultKey(status: 1, output: "", error: "pair_already_configured") == "pairAlready")
        precondition(PairingSetup.resultKey(status: 0, output: "pair_success\n", error: "", operation: .connect) == "pairDone")
        precondition(PairingSetup.resultKey(status: 1, output: "", error: "pair_already_configured", operation: .connect) == "pairAlready")
        for (status, output, error, expected) in [
            (Int32(0), "pair_removed\n", "", "pairRemoved"),
            (1, "", "pair_not_configured", "pairNotConfigured"),
            (1, "", "pair_invalid_code", "pairRemoveInvalid"),
            (1, "", "pair_rate_limited", "pairRemoveRateLimited"),
            (1, "", "pair_active", "pairManageActive"),
            (1, "", "pair_busy", "pairBusy"),
            (1, "", "pair_window_failed", "pairRemoveFailed"),
            (1, "", "User canceled. (-128)", "pairCancelled")
        ] {
            precondition(PairingSetup.resultKey(status: status, output: output, error: error, operation: .remove) == expected)
        }

        let dashboard = DashboardController()
        var paired: Bool? = true
        var runtime: Marker?
        dashboard.readAuthenticatorPaired = { paired }
        dashboard.readRuntime = { runtime }
        let settings = dashboard.makeWindow()
        dashboard.receivedPermissionCheck(true)
        precondition(dashboard.pairingButton.image != nil &&
                     dashboard.pairingButton.title == L10n.text("authenticator"))
        precondition(dashboard.pairingButton.menu == nil, "Authenticator must open its form directly")
        let connected = "authenticatorConnectedStatus"
        let disconnected = "authenticatorDisconnectedStatus"
        let unavailable = "authenticatorStatusUnavailable"
        let statusColors: [String: NSColor] = [
            connected: NightActionButton.successColor,
            disconnected: NSColor(srgbRed: 0.98, green: 0.55, blue: 0.55, alpha: 1),
            unavailable: .secondaryLabelColor
        ]
        func checkStatus(_ key: String, canOpen: Bool = true) {
            precondition(dashboard.pairingStatusLabel.stringValue == L10n.text(key) &&
                         dashboard.pairingButton.isEnabled == canOpen)
            precondition(dashboard.pairingStatusLabel.textColor == statusColors[key] &&
                         dashboard.pairingStatusDot.contentTintColor == statusColors[key],
                         "Incorrect color for \(key)")
        }
        checkStatus(connected)
        paired = nil
        dashboard.pairingButton.performClick(nil)
        precondition(dashboard.pairingOverlay == nil)
        checkStatus(unavailable, canOpen: false)
        paired = true
        dashboard.refreshStatus()
        checkStatus(connected)

        runtime = Marker(paused: false, generation: "test", mode: "shield", testUntil: 600)
        dashboard.pairingButton.performClick(nil)
        precondition(dashboard.pairingOverlay == nil && dashboard.feedback.stringValue == L10n.text("pairManageActive"))
        runtime = Marker(paused: false, generation: "armed", mode: "production", testUntil: 0)

        var attempts: [String] = []
        var finishOperation: ((String) -> Void)?
        dashboard.runAuthenticatorRemoval = { code, completion in
            attempts.append(code)
            finishOperation = completion
        }
        dashboard.runAuthenticatorEnrollment = { _, code, completion in
            attempts.append(code)
            finishOperation = completion
        }
        func openForm(removal: Bool) -> (DashboardPairingOverlay, NightActionButton, NSButton) {
            dashboard.pairingButton.performClick(nil)
            guard let form = dashboard.pairingOverlay else { preconditionFailure("Missing Authenticator form") }
            let confirm = view(withID: removal ? "l10n.pairRemove" : "l10n.pairManageConnect", in: form) as! NightActionButton
            let close = view(withID: "l10n.qrClose", in: form) as! NSButton
            settings.contentView!.layoutSubtreeIfNeeded()
            precondition(form.isRemoval == removal && form.window === settings &&
                         settings.firstResponder === form.codeDisplay && dashboard.busy &&
                         !dashboard.save.isEnabled && !confirm.isEnabled)
            precondition((view(withID: "l10n.pairManageScan", in: form) == nil) == removal)
            precondition(buttons(in: form).count == 2 && close.keyEquivalent == "\u{1b}")
            return (form, confirm, close)
        }

        precondition(settings.makeFirstResponder(dashboard.dial))
        let (closed, _, closeButton) = openForm(removal: true)
        closed.codeDisplay.appendDigit("0")
        closeButton.performClick(nil)
        precondition(attempts.isEmpty && dashboard.pairingOverlay == nil && closed.codeDisplay.digits.isEmpty &&
                     !dashboard.busy && dashboard.pairingButton.actionState == .idle && dashboard.feedback.isHidden &&
                     settings.firstResponder === dashboard.dial,
                     "Closing the form must restore the previous focus without focusing the QR icon")
        let (stale, staleConfirm, _) = openForm(removal: true)
        for digit in "012345" { stale.codeDisplay.appendDigit(String(digit)) }
        precondition(staleConfirm.isEnabled)
        paired = false
        staleConfirm.performClick(nil)
        precondition(attempts.isEmpty && dashboard.pairingOverlay == nil && stale.codeDisplay.digits.isEmpty,
                     "A stale removal must close before authorization")
        checkStatus(disconnected)
        paired = true
        let (removal, remove, closeRemoval) = openForm(removal: true)
        let removalCells = removal.codeDisplay
        for digit in "01234" { removalCells.appendDigit(String(digit)) }
        precondition(!remove.isEnabled)
        removalCells.appendDigit("5")
        precondition(remove.isEnabled && attempts.isEmpty && !removal.isSubmitting)
        remove.performClick(nil)
        remove.performClick(nil)
        precondition(attempts == ["012345"] && removal.isSubmitting && remove.isWorking &&
                     !closeRemoval.isEnabled && removalCells.digits == "012345" && !removalCells.allowsKeyboardEntry)
        paired = nil
        dashboard.refreshStatus()
        checkStatus(connected, canOpen: false)
        paired = true

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        precondition(pasteboard.setString("012346", forType: .string))
        removalCells.pasteCode(from: pasteboard)
        precondition(attempts == ["012345"] && removalCells.digits == "012345")
        finishOperation?("pairCancelled")
        precondition(dashboard.pairingOverlay === removal && !removal.isSubmitting && !remove.isWorking &&
                     settings.firstResponder === removalCells && removalCells.allowsKeyboardEntry &&
                     removalCells.digits == "012345" && !removalCells.isShowingError && remove.isEnabled)
        removalCells.pasteCode(from: pasteboard)
        precondition(attempts.count == 1 && remove.isEnabled && removalCells.digits == "012346")
        remove.performClick(nil)
        precondition(attempts == ["012345", "012346"])
        finishOperation?("pairRemoveInvalid")
        precondition(removalCells.isShowingError && removalCells.digits.isEmpty && !remove.isEnabled &&
                     view(withID: "l10n.pairRemoveInvalid", in: removal) != nil)
        removalCells.pasteCode(from: pasteboard)
        remove.performClick(nil)
        paired = false
        finishOperation?("pairRemoved")
        precondition(attempts == ["012345", "012346", "012346"] && dashboard.pairingOverlay == nil &&
                     removalCells.digits.isEmpty && dashboard.pairingButton.actionState == .removed)
        checkStatus(disconnected)

        precondition(settings.initialFirstResponder === dashboard.dial)
        let menu = DashboardController.makeMainMenu()
        let edit = menu.item(withTitle: L10n.text("editMenu"))?.submenu
        let copy = edit?.item(withTitle: L10n.text("copy"))
        precondition(copy?.target == nil && copy?.action == #selector(NSText.copy(_:)) &&
                     copy?.keyEquivalent == "c" && copy?.keyEquivalentModifierMask == [.command])
        let paste = edit?.item(withTitle: L10n.text("paste"))
        precondition(paste?.target == nil && paste?.action == #selector(NSText.paste(_:)) &&
                     paste?.keyEquivalent == "v" && paste?.keyEquivalentModifierMask == [.command])

        attempts.removeAll()
        let (inline, connect, _) = openForm(removal: false)
        let cells = inline.codeDisplay
        for (character, keyCode) in [("0", 29), ("1", 18), ("x", 7), ("2", 19), ("\u{7f}", 51),
                                     ("2", 19), ("3", 20), ("4", 21), ("5", 23)] {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: settings.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(keyCode))!
            cells.keyDown(with: event)
        }
        precondition(attempts.isEmpty && cells.digits == "012345" && connect.isEnabled)
        paired = nil
        dashboard.refreshStatus()
        checkStatus(unavailable, canOpen: false)
        precondition(dashboard.pairingOverlay === inline && cells.digits == "012345" && !connect.isEnabled)
        paired = false
        dashboard.refreshStatus()
        precondition(connect.isEnabled && attempts.isEmpty)
        connect.performClick(nil)
        precondition(attempts == ["012345"] && connect.isWorking && !cells.allowsKeyboardEntry)
        finishOperation?("pairInvalid")
        precondition(cells.isShowingError && cells.digits.isEmpty && !connect.isEnabled && settings.firstResponder === cells)
        let error = view(withID: "l10n.pairTryAgain", in: inline) as? NSTextField
        precondition(error?.stringValue == L10n.text("pairTryAgain"))
        let instructions = view(withID: "l10n.pairManageScan", in: inline) as! NSTextField
        precondition(instructions.isSelectable && !instructions.isEditable)
        instructions.selectText(nil)
        let selection = instructions.currentEditor() as! NSTextView
        precondition(settings.firstResponder === selection && selection.string == instructions.stringValue)
        selection.setSelectedRange(NSRange(location: 0, length: (instructions.stringValue as NSString).length))
        let textType = selection.writablePasteboardTypes.first!
        precondition(selection.writeSelection(to: pasteboard, types: [textType]), "Copying the QR instructions failed")
        precondition(pasteboard.string(forType: textType) == L10n.text("pairManageScan"))
        inline.focusCodeEntry()
        pasteboard.clearContents()
        precondition(pasteboard.setString("054321", forType: .string))
        cells.pasteCode(from: pasteboard)
        precondition(attempts == ["012345"] && !cells.isShowingError && connect.isEnabled)
        connect.performClick(nil)
        finishOperation?("pairCancelled")
        precondition(cells.allowsKeyboardEntry && settings.firstResponder === cells && !inline.isSubmitting &&
                     cells.digits == "054321" && dashboard.pairingOverlay === inline && connect.isEnabled &&
                     !cells.isShowingError && !connect.isWorking)
        connect.performClick(nil)
        paired = true
        finishOperation?("pairDone")
        precondition(attempts == ["012345", "054321", "054321"] && cells.digits.isEmpty &&
                     dashboard.pairingOverlay == nil && dashboard.pairingButton.actionState == .success)
        checkStatus(connected)
        paired = false
        let (external, _, _) = openForm(removal: false)
        paired = true
        dashboard.refreshStatus()
        precondition(dashboard.pairingOverlay == nil && external.superview == nil && dashboard.save.isEnabled)
        checkStatus(connected)

        let conf = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
            endMinute: 480, timeZone: "Europe/Moscow", mode: "production",
            testUntil: 0, generation: "offscreen-pairing-check")
        var shieldCommands: [String] = []
        var dashboardOpened = false
        let agent = Agent(configuration: conf, exchange: { value in
            let command = value["command"] as! String
            shieldCommands.append(command)
            switch command {
            case "shield_pair_begin":
                return try reply(["ok": true, "pairingUri": dummy, "pairingExpiresIn": 120])
            case "shield_pair_cancel":
                return try reply(["ok": true])
            case "shield_pair_confirm":
                if value["code"] as? String == "012344" {
                    return try reply(["ok": false, "error": "pairing_invalid_code"])
                }
                precondition(value["code"] as? String == "012345")
                return try reply(["ok": true, "paused": false, "blocked": true, "paired": true])
            case "redeem":
                if value["code"] as? String == "701235" {
                    return try reply(["ok": false, "error": "invalid_or_used_code"])
                }
                precondition(value["code"] as? String == "701234")
                return try reply(["ok": true, "blocked": false, "paused": false, "paired": true, "redeemed": true])
            default: preconditionFailure("Unexpected pairing request")
            }
        }, readCodePasteboard: { pasteboard.string(forType: .string) },
           terminate: { precondition(dashboardOpened, "Only successful redemption may end the shield") },
           openDashboard: { dashboardOpened = true })
        agent.readRuntime = { nil }
        let compact = ShieldWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: .borderless, backing: .buffered, defer: false)
        agent.latest = try reply(["ok": true, "blocked": true])
        agent.buildContent(compact)
        let shield = compact.contentView!
        shield.layoutSubtreeIfNeeded()
        precondition(!buttons(in: shield).contains { $0.title == L10n.text("cancelTest") })
        let shortcut = agent.pairingButton!
        precondition(!shortcut.isHidden && !shortcut.isEnabled,
                     "The Authenticator must be visible while pairing status is unknown")
        let pendingStatus = view(withID: "l10n.authenticatorStatusUnavailable", in: shield) as? NSTextField
        precondition(pendingStatus?.textColor == .secondaryLabelColor)
        shortcut.performClick(nil)
        precondition(agent.network.sync { shieldCommands.isEmpty })
        agent.apply(try reply(["ok": true, "paired": false, "blocked": true]))
        shield.layoutSubtreeIfNeeded()
        let disconnectedStatus = view(withID: "l10n.authenticatorDisconnectedStatus", in: shield) as? NSTextField
        precondition(disconnectedStatus?.textColor == NightActionButton.failureColor)
        precondition(shortcut.image === AuthenticatorPresentation.qrIcon && shortcut.image != nil)
        precondition(shortcut.imagePosition == (AppPreferences.isRTL ? .imageRight : .imageLeft))
        let shortcutBounds = shortcut.convert(shortcut.bounds, to: shield)
        precondition(!shortcut.isHidden && shield.bounds.contains(shortcutBounds) &&
                     shortcut.title == L10n.text("authenticator") && shortcut.toolTip == L10n.text("authenticatorDisconnectedStatus"))
        let center = NSPoint(x: shortcutBounds.midX, y: shortcutBounds.midY)
        let hit = shield.hitTest(center)
        precondition(hit === shortcut || hit?.isDescendant(of: shortcut) == true, "Pairing shortcut is obscured")
        precondition(Agent.allowsPointer(in: compact, at: compact.convertPoint(toScreen: shield.convert(center, to: nil))))
        shortcut.performClick(nil)
        wait { !agent.acting }
        let pairing = agent.pairingOverlay!
        precondition(pairing.isEnrollment && !pairing.confirmation.isEnabled)
        precondition(view(withID: "l10n.authenticatorDisconnectedStatus", in: pairing) != nil)
        let close = pairing.closeButton
        shield.layoutSubtreeIfNeeded()
        let closePoint = close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: shield)
        let closeInWindow = shield.convert(closePoint, to: nil)
        precondition(shield.hitTest(closePoint) === close && close.title == L10n.text("qrClose"),
                     "QR close must receive pointer events across its title")
        precondition(Agent.allowsPointer(in: compact, at: compact.convertPoint(toScreen: closeInWindow)),
                     "The pointer filter must allow the QR close button")
        close.performClick(nil)
        wait { !agent.acting }
        precondition(agent.pairingOverlay == nil)
        shortcut.performClick(nil)
        wait { !agent.acting }
        let retryPairing = agent.pairingOverlay!
        let commandsBeforeConfirmation = agent.network.sync { shieldCommands }
        for digit in "012344" { agent.appendDigit(String(digit)) }
        precondition(!agent.acting && retryPairing.confirmation.isEnabled)
        precondition(agent.network.sync { shieldCommands == commandsBeforeConfirmation })
        retryPairing.confirmation.performClick(nil)
        wait { !agent.acting }
        precondition(agent.pairingOverlay?.codeDisplay.isShowingError == true)
        pasteboard.clearContents()
        precondition(pasteboard.setString("012345", forType: .string))
        agent.gate.handleKeyDown(code: 9, flags: .maskControl)
        wait { retryPairing.confirmation.isEnabled && !agent.readingCodePasteboard }
        retryPairing.confirmation.performClick(nil)
        wait { agent.pairingOverlay == nil && !agent.acting }
        precondition(agent.pairingOverlay == nil && agent.latest?.paired == true && !agent.quitting)
        shield.layoutSubtreeIfNeeded()
        let pairedPoint = shortcut.convert(NSPoint(x: shortcut.bounds.midX, y: shortcut.bounds.midY), to: nil)
        precondition(!shortcut.isHidden && Agent.allowsPointer(in: compact, at: compact.convertPoint(toScreen: pairedPoint)),
                     "The Authenticator must still receive pointer events after pairing")
        let connectedStatus = view(withID: "l10n.authenticatorConnectedStatus", in: shield) as? NSTextField
        precondition(connectedStatus?.textColor == NightActionButton.successColor)
        precondition(shortcut.image === AuthenticatorPresentation.qrIcon && shortcut.toolTip == L10n.text("authenticatorConnectedStatus"))
        let commandsAfterPairing = agent.network.sync { shieldCommands }
        agent.appendDigit("7")
        shortcut.performClick(nil)
        let initialUnlock = agent.pairingOverlay!
        precondition(!initialUnlock.isEnrollment && initialUnlock.codeDisplay.digits == "7" && agent.input?.digits.isEmpty == true)
        precondition(view(withID: "l10n.authenticatorConnectedStatus", in: initialUnlock) != nil)
        precondition(view(withID: "l10n.scanAuthenticator", in: initialUnlock) == nil)
        initialUnlock.closeButton.performClick(nil)
        precondition(agent.pairingOverlay == nil && initialUnlock.codeDisplay.digits.isEmpty)
        shortcut.performClick(nil)
        let unlock = agent.pairingOverlay!
        let prompt = view(withID: "l10n.confirmFromAuthenticator", in: unlock) as? NSTextField
        precondition(prompt?.stringValue == L10n.text("confirmFromAuthenticator") && prompt?.isHidden == false)
        precondition(unlock.codeDisplay.accessibilityLabel() == L10n.text("confirmFromAuthenticator"))
        precondition(agent.network.sync { shieldCommands == commandsAfterPairing },
                     "Opening existing code entry must make no service request")
        for invalid in ["code: 701234", "7012345", "７０１２３４"] {
            pasteboard.clearContents()
            precondition(pasteboard.setString(invalid, forType: .string))
            agent.gate.handleKeyDown(code: 9, flags: .maskControl)
            wait { !agent.readingCodePasteboard && !agent.acting }
            precondition(unlock.codeDisplay.digits.isEmpty && agent.network.sync { shieldCommands == commandsAfterPairing })
        }
        for digit in "701235" { agent.appendDigit(String(digit)) }
        precondition(unlock.confirmation.isEnabled && !agent.acting && !dashboardOpened)
        unlock.confirmation.performClick(nil)
        wait { !agent.acting }
        precondition(unlock.codeDisplay.isShowingError && unlock.message.stringValue == L10n.text("invalidCode"))
        pasteboard.clearContents()
        precondition(pasteboard.setString(" 701 234\n", forType: .string))
        agent.gate.handleKeyDown(code: 9, flags: .maskControl)
        wait { unlock.confirmation.isEnabled && !agent.readingCodePasteboard }
        precondition(!agent.acting && !dashboardOpened)
        unlock.confirmation.performClick(nil)
        wait { !agent.acting && dashboardOpened }
        precondition(agent.pairingOverlay == nil && agent.network.sync { shieldCommands == commandsAfterPairing + ["redeem", "redeem"] })
        print("PASS: six-digit input, Ctrl+V enrollment and redemption, and Authenticator access on the shield")
    }

    static func dashboardChecks() throws {
        let originalZone = ProcessInfo.processInfo.environment["TZ"]
        setenv("TZ", "Etc/UTC", 1)
        NSTimeZone.resetSystemTimeZone()
        defer {
            if let originalZone { setenv("TZ", originalZone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
            AppPreferences.previewLanguage = nil
            AppPreferences.previewAccent = nil
            AppPreferences.previewSetupCompleted = nil; AppPreferences.previewAccess = nil
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        AppPreferences.applyAppearance()
        precondition(NSApp.appearance?.name == .darkAqua, "NightLock must use dark appearance even after Aqua")
        for (index, locale) in AppPreferences.languages.enumerated() {
            let language = locale.0
            AppPreferences.previewLanguage = language
            let accent = InterfaceAccent.allCases[index % InterfaceAccent.allCases.count]
            AppPreferences.previewAccent = accent
            AppPreferences.previewSetupCompleted = true; AppPreferences.previewAccess = true
            AppPreferences.applyAppearance()
            let controller = DashboardController()
            var paired: Bool? = true
            controller.readAuthenticatorPaired = { paired }
            controller.readRuntime = { nil }
            let window = controller.makeWindow()
            controller.receivedPermissionCheck(true)
            let content = window.contentView!
            content.layoutSubtreeIfNeeded()
            let cards = (content.subviews.first as? NSStackView)?.arrangedSubviews.compactMap { $0 as? SurfaceView } ?? []
            precondition(cards.count == 2, "The dashboard must use two cards")
            precondition(controller.dial.isDescendant(of: cards[0]) && controller.active.isDescendant(of: cards[0]))
            let dialFrame = controller.dial.convert(controller.dial.bounds, to: cards[0])
            precondition(abs(dialFrame.midX - cards[0].bounds.midX) < 1, "Dial must be centered")
            for control in [controller.save, controller.startNowButton, controller.accentPicker,
                            controller.language, controller.pairingButton] as [NSView] {
                precondition(control.isDescendant(of: cards[1]), "Preferences and actions must share the lower card")
            }
            precondition(controller.setupSurface == nil, "Completed onboarding was shown again")
            precondition(!window.styleMask.contains(.resizable))
            precondition(window.minSize == window.maxSize)
            precondition(controller.save.title == L10n.text("applySchedule"))
            precondition(controller.testDuration.numberOfItems == 2)
            precondition(controller.accentPicker.numberOfItems == InterfaceAccent.allCases.count)
            precondition(controller.accentPicker.selectedItem?.representedObject as? String == accent.rawValue)
            let frame = controller.save.convert(controller.save.bounds, to: content)
            precondition(content.bounds.contains(frame), "Save button was clipped in \(language)")
            let hit = content.hitTest(NSPoint(x: frame.midX, y: frame.midY))
            precondition(hit === controller.save, "Save button cannot receive clicks")
            let testFrame = controller.testButton.convert(controller.testButton.bounds, to: content)
            precondition(content.bounds.contains(testFrame), "Test button was clipped")
            precondition(content.hitTest(NSPoint(x: testFrame.midX, y: testFrame.midY)) === controller.testButton)
            for pairingState in [true, false, nil] as [Bool?] {
                paired = pairingState
                controller.refreshStatus()
                content.layoutSubtreeIfNeeded()
                let statusLabel = controller.pairingStatusLabel
                let statusFrame = statusLabel.convert(statusLabel.bounds, to: content)
                precondition(content.bounds.contains(statusFrame) &&
                             statusFrame.width + 1 >= statusLabel.intrinsicContentSize.width,
                             "Authenticator status was clipped in \(language)")
                let dot = controller.pairingStatusDot
                let dotFrame = dot.convert(dot.bounds, to: content)
                precondition(dot.image != nil && content.bounds.contains(dotFrame) &&
                             abs(dotFrame.midY - statusFrame.midY) < 1 &&
                             (AppPreferences.isRTL ? statusFrame.maxX < dotFrame.minX : dotFrame.maxX < statusFrame.minX),
                             "Authenticator status marker was misplaced in \(language)")
                guard let pairingState else { continue }
                controller.pairingButton.performClick(nil)
                let form = controller.pairingOverlay!
                content.layoutSubtreeIfNeeded()
                precondition(form.isRemoval == pairingState)
                precondition(form.subviews.count == 1 && content.bounds.contains(form.subviews[0].frame),
                             "Authenticator form was clipped in \(language)")
                for control in buttons(in: form) + [form.codeDisplay as NSView] {
                    precondition(content.bounds.contains(control.convert(control.bounds, to: content)),
                                 "Authenticator control was clipped in \(language)")
                }
                precondition(form.accessibilityPerformCancel() && controller.pairingOverlay == nil)
            }
            let selection = NightSchedule(startMinute: 1380, endMinute: 480, timeZone: "auto")
            var saved = Configuration(version: 2, targetUID: getuid(), startMinute: selection.startMinute,
                endMinute: selection.endMinute, timeZone: selection.timeZone, mode: "production",
                testUntil: 0, generation: "draft-check")
            controller.config = nil
            controller.buildContent(window, selection: selection)
            let scheduleContent = window.contentView!
            let timestamp = ISO8601DateFormatter()
            let within = timestamp.date(from: "2026-11-21T02:00:00Z")!
            let outside = timestamp.date(from: "2026-11-21T08:00:00Z")!
            controller.updateStartAvailability(at: within)
            precondition(!controller.startNowButton.isHidden && !controller.startNowButton.isEnabled,
                         "Start now stays visible and disabled before Apply")
            saved.scheduleConfigured = true
            controller.config = saved
            controller.updateLabels()
            let range = AppPreferences.isRTL ? "\u{2066}23:00–08:00\u{2069}" : "23:00–08:00"
            precondition(controller.active.stringValue == L10n.text("appliedSchedule", range))
            controller.updateStartAvailability(at: outside)
            precondition(!controller.startNowButton.isHidden && !controller.startNowButton.isEnabled,
                         "Start now stays visible and disables at the end of a block")
            controller.updateStartAvailability(at: within)
            scheduleContent.layoutSubtreeIfNeeded()
            precondition(!controller.startNowButton.isHidden && controller.startNowButton.isEnabled)
            let startFrame = controller.startNowButton.convert(controller.startNowButton.bounds, to: scheduleContent)
            let applyFrame = controller.save.convert(controller.save.bounds, to: scheduleContent)
            precondition(scheduleContent.bounds.contains(startFrame) && !startFrame.intersects(applyFrame))
            precondition(AppPreferences.isRTL ? startFrame.maxX < applyFrame.minX : startFrame.minX > applyFrame.maxX)
            let appearanceFrame = controller.accentPicker.convert(controller.accentPicker.bounds, to: scheduleContent)
            precondition(AppPreferences.isRTL ? appearanceFrame.maxX < startFrame.minX
                                             : startFrame.maxX < appearanceFrame.minX)
            let otherAccent = (index + 1) % InterfaceAccent.allCases.count
            controller.accentPicker.selectItem(at: otherAccent)
            controller.changeAccent()
            controller.updateStartAvailability(at: within)
            precondition(controller.startNowButton.isEnabled && AppPreferences.accent == InterfaceAccent.allCases[otherAccent])
            precondition([controller.save, controller.startNowButton, controller.testButton, controller.pairingButton]
                .allSatisfy { !$0.emphasized }, "Dashboard actions must use the same idle appearance")
            precondition(controller.currentSelection() == selection)
            controller.accentPicker.selectItem(at: index % InterfaceAccent.allCases.count)
            controller.changeAccent()
            let otherLanguage = (index + 1) % AppPreferences.languages.count
            controller.showFeedback("accessRequiredToApply")
            controller.language.selectItem(at: otherLanguage)
            controller.changeLanguage()
            controller.updateStartAvailability(at: within)
            precondition(controller.startNowButton.isEnabled && AppPreferences.language == AppPreferences.languages[otherLanguage].0)
            precondition(controller.currentSelection() == selection && controller.save.title == L10n.text("applySchedule"))
            precondition(controller.feedback.stringValue == L10n.text("accessRequiredToApply") &&
                         !controller.feedback.isHidden)
            controller.showFeedback(nil)
            controller.language.selectItem(at: index)
            controller.changeLanguage()
            let savedContent = window.contentView!
            savedContent.layoutSubtreeIfNeeded()
            let savedStack = savedContent.subviews.first as! NSStackView
            let lowerCard = savedStack.arrangedSubviews.compactMap { $0 as? SurfaceView }[1]
            let cardBefore = lowerCard.frame
            let windowBefore = window.frame
            let saveButton = controller.save
            let buttonBefore = saveButton.frame
            let titleBefore = saveButton.title
            precondition(cardBefore.height <= 150, "The lower card must stay compact")
            controller.showFeedback("accessRequiredToApply")
            savedContent.layoutSubtreeIfNeeded()
            precondition(controller.feedback.isDescendant(of: lowerCard) && !controller.feedback.isHidden &&
                         lowerCard.frame == cardBefore && window.frame == windowBefore &&
                         saveButton.frame == buttonBefore,
                         "Inline access feedback must keep the controls fixed")
            controller.showFeedback(nil)
            controller.showScheduleSaved()
            savedContent.layoutSubtreeIfNeeded()
            precondition(saveButton.actionState == .success && saveButton.title == titleBefore &&
                         controller.feedback.isHidden && controller.feedback.stringValue.isEmpty &&
                         savedContent.subviews.allSatisfy { $0 === savedStack || $0.isHidden },
                         "Save confirmation must appear on Apply only")
            precondition(lowerCard.frame == cardBefore && window.frame == windowBefore &&
                         saveButton.frame == buttonBefore,
                         "Showing the result must keep the button, card and window fixed")
            controller.accentPicker.selectItem(at: otherAccent)
            controller.changeAccent()
            precondition(controller.save.actionState == .success && controller.feedback.isHidden)
            controller.dial.adjust(5)
            precondition(controller.start.stringValue == L10n.clock(controller.dial.start) && !controller.start.isEditable)
            precondition(controller.save.actionState == .idle && controller.feedback.isHidden,
                         "Editing the schedule must clear the saved result")
            if index == 0 {
                controller.showFeedback("accessRequiredToApply")
                controller.dial.adjust(5)
                precondition(controller.feedback.isHidden && controller.feedback.stringValue.isEmpty,
                             "Editing the schedule must clear inline feedback")
                let currentContent = window.contentView!
                let currentButton = controller.save
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                currentContent.layoutSubtreeIfNeeded()
                let sizeBeforeTimeout = window.frame.size
                let buttonBeforeTimeout = currentButton.frame
                controller.showScheduleSaved(dismissAfter: 0.05)
                precondition(currentButton.actionState == .success && controller.feedback.isHidden)
                wait { currentButton.actionState == .idle }
                currentContent.layoutSubtreeIfNeeded()
                precondition(window.frame.size == sizeBeforeTimeout && currentButton.frame == buttonBeforeTimeout,
                             "Result layout changed from \(sizeBeforeTimeout), \(buttonBeforeTimeout) to \(window.frame.size), \(currentButton.frame)")
            }
            let unsavedHours = controller.currentSelection()
            controller.language.selectItem(at: otherLanguage)
            controller.changeLanguage()
            controller.updateStartAvailability(at: within)
            precondition(controller.currentSelection() == unsavedHours && !controller.startNowButton.isEnabled)
            controller.language.selectItem(at: index)
            controller.changeLanguage()
            for end in [475, 485] {
                let adjusted = NightSchedule(startMinute: 1380, endMinute: end, timeZone: "auto")
                var revised = Configuration(version: 2, targetUID: getuid(), startMinute: adjusted.startMinute,
                    endMinute: adjusted.endMinute, timeZone: adjusted.timeZone, mode: "production",
                    testUntil: 0, generation: "adjusted-end-check")
                revised.scheduleConfigured = true
                controller.buildContent(window, selection: adjusted)
                controller.updateStartAvailability(at: within)
                precondition(!controller.startNowButton.isHidden && !controller.startNowButton.isEnabled,
                             "Modifying the end time requires Apply")
                controller.config = revised
                controller.updateStartAvailability(at: outside)
                precondition(!controller.startNowButton.isHidden && controller.startNowButton.isEnabled == (end == 485))
                let boundary = outside.addingTimeInterval(Double(end - 480) * 60)
                controller.updateStartAvailability(at: boundary.addingTimeInterval(-1))
                precondition(controller.startNowButton.isEnabled)
                controller.updateStartAvailability(at: boundary)
                precondition(!controller.startNowButton.isHidden && !controller.startNowButton.isEnabled)
                controller.config = saved
            }
            let draft = NightSchedule(startMinute: 1045, endMinute: 420, timeZone: "Asia/Tokyo")
            controller.buildContent(window, selection: draft)
            let actual = controller.currentSelection()
            precondition(actual.startMinute == draft.startMinute && actual.endMinute == draft.endMinute && actual.timeZone == "auto")
            window.contentView!.layoutSubtreeIfNeeded()
            let dial = controller.dial
            let origin = dial.convert(dial.point(draft.startMinute), to: nil)
            let destination = dial.convert(dial.point(1080), to: nil)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: origin, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: destination, modifierFlags: [], timestamp: 1,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            dial.mouseDown(with: down); dial.mouseDragged(with: drag)
            precondition(controller.currentSelection().startMinute == 1080 &&
                         controller.currentSelection().endMinute == draft.endMinute,
                         "Dragging a handle did not update the time field")
            var config = Configuration(version: 2, targetUID: getuid(), startMinute: 1380, endMinute: 480,
                timeZone: "Etc/GMT-3", mode: "shield", testUntil: 600, generation: "compact-check")
            config.testSleepEnabled = false
            let agent = Agent(configuration: config)
            let compact = ShieldWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                styleMask: .borderless, backing: .buffered, defer: false)
            agent.buildContent(compact)
            let shield = compact.contentView!
            shield.layoutSubtreeIfNeeded()
            let shieldButtons = buttons(in: shield)
            let frames = shieldButtons.map { $0.convert($0.bounds, to: shield) }
            for (index, button) in shieldButtons.enumerated() {
                let frame = button.convert(button.bounds, to: shield)
                precondition(shield.bounds.contains(frame) && frame.width > 0 && frame.height > 0,
                             "Shield button was clipped in \(language)")
                precondition(!frames.dropFirst(index + 1).contains(where: { frame.intersects($0) }),
                             "Shield controls overlap in \(language)")
            }
            let extensionFrame = agent.extendButton!.convert(agent.extendButton!.bounds, to: shield)
            let sleepFrame = agent.sleepButton!.convert(agent.sleepButton!.bounds, to: shield)
            precondition(extensionFrame.minY > sleepFrame.maxY, "Sleep must be separate from the extension")
            precondition(L10n.text("authenticatorHint") != "authenticatorHint")
        }
        AppPreferences.previewSetupCompleted = true; AppPreferences.previewAccess = false
        let recovery = DashboardController(); let window = recovery.makeWindow()
        precondition(recovery.setupSurface == nil, "Permission recovery must be requested by the test action")
        precondition(!window.isVisible)
        try recovery.currentSelection().validate()
        print("PASS: dark-only settings across 11 languages and all accents, compact shield layout")
    }

    static func scheduleAuthorizationChecks() {
        let dashboard = DashboardController()
        let window = dashboard.makeWindow()
        dashboard.window = window
        var capability: Int32? = 2
        var openSettings = false
        var permissionRequests = 0
        var accessSheets = 0
        var authorizationRequests = 0
        var foreground = true
        var complete: ((DashboardController.ScheduleOutcome) -> Void)?
        dashboard.canShowScheduleResult = { _ in foreground }
        dashboard.runPermissionHelper = { command, callback in
            if command == "request-permissions" { permissionRequests += 1; callback(0) }
            else { precondition(command == "check-permissions"); callback(capability) }
        }
        dashboard.presentAccessSheet = { _, callback in
            accessSheets += 1
            callback(openSettings)
        }
        dashboard.runScheduleHelper = { arguments, callback in
            precondition(arguments.hasPrefix("schedule --start-minute ") && arguments.hasSuffix(" --arm"))
            authorizationRequests += 1
            complete = callback
        }

        dashboard.beginAccessSetupOnOpen()
        dashboard.beginAccessSetupOnOpen()
        dashboard.saveSchedule()
        precondition(accessSheets == 1 && permissionRequests == 0 && authorizationRequests == 0 &&
                     !dashboard.save.isEnabled && !dashboard.testButton.isEnabled && dashboard.dial.allowsEditing)
        openSettings = true
        dashboard.configureAccess()
        precondition(accessSheets == 2 && permissionRequests == 1 && dashboard.waitingForPermission)
        capability = 0
        dashboard.refreshStatus()
        precondition(dashboard.accessReady && dashboard.save.isEnabled && !dashboard.waitingForPermission &&
                     dashboard.testButton.isEnabled && authorizationRequests == 0)

        let content = window.contentView!
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        content.layoutSubtreeIfNeeded()
        let contentViews = content.subviews.filter { !$0.isHidden }
        let button = dashboard.save
        let originalFrame = button.frame
        let originalWindow = window.frame
        let originalTitle = button.title
        let draft = dashboard.currentSelection()
        dashboard.saveSchedule()
        dashboard.saveSchedule()
        content.layoutSubtreeIfNeeded()
        precondition(authorizationRequests == 1 && button.actionState == .working && !button.isEnabled &&
                     button.title == originalTitle && button.frame == originalFrame && window.frame == originalWindow &&
                     dashboard.feedback.isHidden)
        foreground = false
        complete?(.canceled)
        precondition(button.actionState == .idle && dashboard.feedback.isHidden && dashboard.currentSelection() == draft,
                     "Cancel must restore the idle button and preserve the draft")
        foreground = true
        dashboard.updateScheduleResultPresentation()
        content.layoutSubtreeIfNeeded()
        precondition(button.actionState == .idle && button.isEnabled && button.title == originalTitle &&
                     button.frame == originalFrame && window.frame == originalWindow &&
                     dashboard.feedback.isHidden && dashboard.feedback.stringValue.isEmpty &&
                     content.subviews.filter { !$0.isHidden } == contentViews,
                     "Returning to the foreground after cancel must not show an error")

        foreground = false
        dashboard.finishScheduleAction(.saved, applyingSchedule: true, dismissAfter: 0.05)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        precondition(button.actionState == .idle && dashboard.feedback.isHidden)
        foreground = true
        dashboard.updateScheduleResultPresentation()
        content.layoutSubtreeIfNeeded()
        precondition(button.actionState == .success && dashboard.feedback.isHidden &&
                     dashboard.feedback.stringValue.isEmpty && button.frame == originalFrame &&
                     button.title == originalTitle && window.frame == originalWindow &&
                     content.subviews.filter { !$0.isHidden } == contentViews,
                     "Save must appear on the unchanged Apply button when the window returns")
        foreground = false
        dashboard.updateScheduleResultPresentation()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        foreground = true
        dashboard.updateScheduleResultPresentation()
        precondition(button.actionState == .idle && dashboard.feedback.isHidden,
                     "A result that has already been shown must expire without reappearing")

        dashboard.saveSchedule()
        complete?(.saved)
        precondition(authorizationRequests == 2 && button.actionState == .success && dashboard.feedback.isHidden)
        dashboard.saveSchedule()
        complete?(.failed)
        precondition(authorizationRequests == 3 && button.actionState == .failure && dashboard.feedback.isHidden &&
                     (button.accessibilityValue() as? String) == L10n.text("failed"))
        dashboard.saveSchedule()
        complete?(.permissionRequired)
        content.layoutSubtreeIfNeeded()
        precondition(authorizationRequests == 4 && accessSheets == 2 && !dashboard.save.isEnabled &&
                     button.actionState == .failure && !dashboard.feedback.isHidden &&
                     dashboard.feedback.stringValue == L10n.text("accessRequiredToApply") &&
                     button.frame == originalFrame && window.frame == originalWindow)
        let ready = DashboardController()
        ready.window = ready.makeWindow()
        ready.runPermissionHelper = dashboard.runPermissionHelper
        ready.presentAccessSheet = { _, _ in preconditionFailure("Existing access should not prompt") }
        ready.beginAccessSetupOnOpen()
        precondition(ready.accessReady && ready.save.isEnabled && ready.feedback.isHidden)
        precondition(DashboardController.scheduleOutcome(status: 0, output: Data("{\"ok\":true}".utf8), error: Data()) == .saved)
        precondition(DashboardController.scheduleOutcome(status: 1, output: Data(), error: Data("(-128)".utf8)) == .canceled)
        precondition(DashboardController.scheduleOutcome(status: 1, output: Data(),
                                                         error: Data("permission_required: macOS".utf8)) == .permissionRequired)
        print("PASS: access setup, single authorization per click, fixed progress and foreground completion")
    }
}
