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

    static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try dashboardChecks()
        try pairingChecks()
        try animationChecks()
        precondition(PermissionRepair.shouldReset(build: "new", previous: "old", capable: false))
        precondition(!PermissionRepair.shouldReset(build: "new", previous: "new", capable: false), "Repair must not erase a fresh permission on retry")
        precondition(!PermissionRepair.shouldReset(build: "new", previous: "old", capable: true))
        precondition(!PermissionRepair.shouldReset(build: "", previous: nil, capable: false))
        let recoveryState = DashboardController()
        recoveryState.receivedPermissionCheck(false)
        precondition(recoveryState.waitingForPermission)
        recoveryState.receivedPermissionCheck(nil)
        precondition(recoveryState.waitingForPermission)
        recoveryState.receivedPermissionCheck(true)
        precondition(!recoveryState.waitingForPermission && !recoveryState.launching && !recoveryState.testActive,
                     "Granting a permission must not silently activate protection")
        let keyboard = KeyboardGate()
        var typed = ""
        keyboard.digit = { typed += $0 }
        keyboard.erase = { typed.removeLast() }
        for code: Int64 in [18, 83, 36, 76, 12, 117, 127, 51, 29] { keyboard.handleKeyDown(code: code, flags: []) }
        keyboard.handleKeyDown(code: 19, flags: [.maskCommand])
        precondition(typed == "10", "Only number keys and Backspace should affect the code")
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
            let agent = Agent(configuration: config, exchange: { value in
                lock.lock(); sent = value; lock.unlock()
                if command == "extend" {
                    return try reply(["ok": true, "blocked": false, "paused": false,
                        "allowedUntil": Date().timeIntervalSince1970 + 900, "extensionAvailable": false])
                }
                if command == "sleep_now" {
                    return try reply(["ok": true, "blocked": true, "paused": false, "sleepPending": true])
                }
                return try reply(["ok": true, "paused": true])
            }, terminate: { terminated = true })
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
            precondition(controls.count == 4)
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
            precondition(!agent.gate.enabled && !window.isVisible)
        }
        print("PASS: offscreen countdown, numeric input, extension, full stop and sleep action; no power commands executed")
    }

    static func animationChecks() throws {
        precondition(ShieldAnimation.allCases.count == 6)
        for name in ["galaxy", "blackHole", "planet"] { precondition(ShieldAnimation(rawValue: name) == nil) }
        for (index, locale) in AppPreferences.languages.enumerated() {
            let language = locale.0
            AppPreferences.previewLanguage = language
            defer { AppPreferences.previewLanguage = nil }
            let config = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
                endMinute: 480, timeZone: "Etc/GMT-3", mode: "production", testUntil: 0,
                generation: "animation-check")
            var saved: [ShieldAnimation] = []
            let agent = Agent(configuration: config, exchange: { _ in
                preconditionFailure("Changing the animation must not contact the lock service")
            }, saveAnimation: { saved.append($0) })
            let rect = index.isMultiple(of: 2)
                ? NSRect(x: 0, y: 0, width: 390, height: 844)
                : NSRect(x: 0, y: 0, width: 700, height: 500)
            let window = ShieldWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            let other = ShieldWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            let secondary = ShieldBackdrop()
            other.contentView = secondary
            agent.windows = [window, other]
            agent.latest = try reply(["ok": true, "paired": true, "extensionAvailable": true])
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
            let toggle = buttons(in: shield).first { $0.identifier?.rawValue == "l10n.shieldAnimations" }!
            let selections = ShieldAnimation.allCases.filter { $0 != shield.animation }
            for choice in selections {
                toggle.performClick(nil)
                shield.layoutSubtreeIfNeeded()
                let sceneButtons = buttons(in: shield).filter { $0.identifier?.rawValue.hasPrefix("l10n.animation-") == true }
                precondition(sceneButtons.count == ShieldAnimation.allCases.count)
                let button = sceneButtons.first { $0.identifier?.rawValue == "l10n.\(choice.labelKey)" }!
                let frame = button.convert(button.bounds, to: shield)
                precondition(shield.bounds.contains(frame) && !frame.isEmpty, "Animation control is outside \(language) shield")
                let hit = shield.hitTest(NSPoint(x: frame.midX, y: frame.midY))
                precondition(hit === button || hit?.isDescendant(of: button) == true, "Pointer cannot reach \(choice) in \(language)")
                button.performClick(nil)
                precondition(shield.animation == choice && secondary.animation == choice)
                precondition(agent.input?.digits == "12" && !agent.acting)
                precondition(agent.remainingLabel?.stringValue == countdown && agent.extendButton?.isEnabled == true)
                precondition(!buttons(in: shield).contains { $0.identifier?.rawValue.hasPrefix("l10n.animation-") == true })
            }
            precondition(saved == selections)
            precondition(!agent.gate.enabled && !window.isVisible && !other.isVisible)
        }
        print("PASS: all animation choices are clickable, update both displays, and save without changing the lock")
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

        let conf = Configuration(version: 2, targetUID: getuid(), startMinute: 1380,
            endMinute: 480, timeZone: "Europe/Moscow", mode: "production",
            testUntil: 0, generation: "offscreen-pairing-check")
        let agent = Agent(configuration: conf, exchange: { value in
            switch value["command"] as? String {
            case "shield_pair_begin":
                return try reply(["ok": true, "pairingUri": dummy, "pairingExpiresIn": 120])
            case "shield_pair_cancel":
                return try reply(["ok": true])
            case "shield_pair_confirm":
                precondition(value["code"] as? String == "012345")
                return try reply(["ok": true, "paused": false, "blocked": true, "paired": true])
            default: preconditionFailure("Unexpected pairing request")
            }
        }, terminate: { preconditionFailure("Pairing must keep the shield active") })
        let compact = ShieldWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: .borderless, backing: .buffered, defer: false)
        agent.latest = try reply(["ok": true, "paired": false, "blocked": true])
        agent.buildContent(compact)
        let shield = compact.contentView!
        shield.layoutSubtreeIfNeeded()
        let shortcut = agent.pairingButton!
        let shortcutBounds = shortcut.convert(shortcut.bounds, to: shield)
        precondition(!shortcut.isHidden && shield.bounds.contains(shortcutBounds))
        let center = NSPoint(x: shortcutBounds.midX, y: shortcutBounds.midY)
        let hit = shield.hitTest(center)
        precondition(hit === shortcut || hit?.isDescendant(of: shortcut) == true, "Pairing shortcut is obscured")
        shortcut.performClick(nil)
        wait { !agent.acting }
        precondition(agent.pairingOverlay != nil)
        agent.pairingOverlay?.closeButton.performClick(nil)
        wait { !agent.acting }
        precondition(agent.pairingOverlay == nil)
        shortcut.performClick(nil)
        wait { !agent.acting }
        precondition(agent.pairingOverlay != nil)
        for digit in "012345" { agent.appendDigit(String(digit)) }
        wait { !agent.acting }
        precondition(agent.pairingOverlay == nil && agent.latest?.paired == true && !agent.quitting)
        print("PASS: QR rendering, six-digit confirmation and cancellation on the production shield")
    }

    static func dashboardChecks() throws {
        defer {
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
            let window = controller.makeWindow()
            let content = window.contentView!
            content.layoutSubtreeIfNeeded()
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
            let selection = NightSchedule(startMinute: 1380, endMinute: 480, timeZone: "Etc/UTC")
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
            precondition(controller.startNowButton.isHidden, "Start now requires an applied schedule")
            saved.scheduleConfigured = true
            controller.config = saved
            controller.updateStartAvailability(at: outside)
            precondition(controller.startNowButton.isHidden, "Start now must be hidden at the end of a block")
            controller.updateStartAvailability(at: within)
            scheduleContent.layoutSubtreeIfNeeded()
            precondition(!controller.startNowButton.isHidden && controller.startNowButton.isEnabled)
            let startFrame = controller.startNowButton.convert(controller.startNowButton.bounds, to: scheduleContent)
            let applyFrame = controller.save.convert(controller.save.bounds, to: scheduleContent)
            precondition(scheduleContent.bounds.contains(startFrame) && !startFrame.intersects(applyFrame))
            precondition(AppPreferences.isRTL ? startFrame.maxX < applyFrame.minX : startFrame.minX > applyFrame.maxX)
            let otherAccent = (index + 1) % InterfaceAccent.allCases.count
            controller.accentPicker.selectItem(at: otherAccent)
            controller.changeAccent()
            controller.updateStartAvailability(at: within)
            precondition(controller.startNowButton.isHidden && AppPreferences.accent == accent)
            controller.accentPicker.selectItem(at: index % InterfaceAccent.allCases.count)
            let otherLanguage = (index + 1) % AppPreferences.languages.count
            controller.language.selectItem(at: otherLanguage)
            controller.changeLanguage()
            controller.updateStartAvailability(at: within)
            precondition(controller.startNowButton.isHidden && AppPreferences.language == language)
            controller.language.selectItem(at: index)
            controller.showApplyFeedback("allApplied", color: ShieldDesign.accent)
            scheduleContent.layoutSubtreeIfNeeded()
            precondition(!controller.applyFeedback.isHidden && controller.applyFeedback.font!.pointSize >= 16)
            controller.dial.adjust(5)
            precondition(controller.start.stringValue == L10n.clock(controller.dial.start) && !controller.start.isEditable)
            precondition(controller.applyFeedback.isHidden)
            let draft = NightSchedule(startMinute: 1045, endMinute: 420, timeZone: "Asia/Tokyo")
            controller.buildContent(window, selection: draft)
            let actual = controller.currentSelection()
            precondition(actual.startMinute == draft.startMinute && actual.endMinute == draft.endMinute && actual.timeZone == draft.timeZone)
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
        recovery.buildContent(window, selection: NightSchedule(startMinute: 1380, endMinute: 480, timeZone: "Etc/GMT-3"))
        precondition(recovery.zone.stringValue == "UTC+03:00")
        let fixed = recovery.currentSelection()
        try fixed.validate()
        precondition(recovery.zones.contains(fixed.timeZone), "Fixed UTC+03:00 must be selectable for save and test")
        print("PASS: dark-only settings across 11 languages and all accents, compact shield layout")
    }
}
