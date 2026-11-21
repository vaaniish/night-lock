import AppKit
import ApplicationServices

final class CanvasView: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let background = NSColor(srgbRed: 0.078, green: 0.098, blue: 0.099, alpha: 1)
        background.setFill()
        dirtyRect.fill()
    }
}

final class SurfaceView: NSView {
    let inset: CGFloat
    init(inset: CGFloat = 24) {
        self.inset = inset
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 16
        updateSurface()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    func updateSurface() {
        layer?.backgroundColor = NSColor(srgbRed: 0.117, green: 0.145, blue: 0.141, alpha: 1).cgColor
        layer?.borderColor = ShieldDesign.accent.withAlphaComponent(0.13).cgColor
        layer?.borderWidth = 1
    }
    func wrap(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            view.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            view.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -inset)
        ])
    }
}

final class DashboardController: NSObject, NSApplicationDelegate, NSComboBoxDelegate {
    var window: NSWindow?
    var timer: Timer?
    var status = NSTextField(labelWithString: "")
    var active = NSTextField(wrappingLabelWithString: "")
    var pending = NSTextField(wrappingLabelWithString: "")
    var feedback = NSTextField(wrappingLabelWithString: "")
    var applyFeedback = NSTextField(wrappingLabelWithString: "")
    var start = NSTextField(labelWithString: "")
    var end = NSTextField(labelWithString: "")
    var zone = NSComboBox()
    var language = NSPopUpButton()
    var accentPicker = NSPopUpButton()
    var testDuration = NSPopUpButton()
    var save = NSButton()
    var startNowButton = NSButton()
    var dial = ScheduleDial()
    var setupSurface: SurfaceView?
    var config: Configuration?
    var saving = false
    var launching = false
    var testActive = false
    var testButton = NSButton()
    var pairingButton = NSButton()
    var pairing = false
    var busy: Bool { saving || launching || pairing }
    var polling = false
    var waitingForPermission = false
    var checkingPermission = false
    var lastPermissionCheck: TimeInterval = 0
    // Foundation accepts fixed Etc zones but omits them from its advertised list.
    let zones = Array(Set(["UTC", "Etc/GMT-3"] + TimeZone.knownTimeZoneIdentifiers)).sorted()

    func applicationDidFinishLaunching(_ notification: Notification) { show() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func label(_ key: String, size: CGFloat = 14, weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: L10n.text(key))
        view.font = .systemFont(ofSize: size, weight: weight)
        view.alignment = AppPreferences.isRTL ? .right : .left
        if secondary { view.textColor = .secondaryLabelColor }
        return view
    }
    func column(_ views: [NSView], spacing: CGFloat = 16) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = AppPreferences.isRTL ? .trailing : .leading; stack.spacing = spacing
        return stack
    }
    func size(_ view: NSView, width: CGFloat? = nil, height: CGFloat? = nil) {
        if let width = width { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height = height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
    }
    func timeLabel(_ minute: Int) -> NSTextField {
        let label = NSTextField(labelWithString: L10n.clock(minute))
        label.font = .monospacedDigitSystemFont(ofSize: 30, weight: .medium)
        return label
    }

    func makeWindow() -> NSWindow {
        config = try? loadConfiguration()
        let value = config?.pendingSchedule?.schedule ?? config?.displaySchedule
            ?? NightSchedule(startMinute: 1380, endMinute: 480, timeZone: TimeZone.current.identifier)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "NightLock"; window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = window.frame.size
        window.maxSize = window.frame.size
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        buildContent(window, selection: value)
        return window
    }

    func buildContent(_ window: NSWindow, selection: NightSchedule) {
        let content = CanvasView()
        window.contentView = content
        content.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight
        let title = NSTextField(labelWithString: "NightLock")
        title.font = .systemFont(ofSize: 32, weight: .bold)
        let identity = column([title, label("subtitle", size: 15, secondary: true)], spacing: 7)
        status = label("off", size: 13, weight: .medium)
        status.textColor = .secondaryLabelColor
        let header = NSStackView(views: AppPreferences.isRTL ? [status, NSView(), identity] : [identity, NSView(), status])
        header.alignment = .centerY; header.distribution = .fill

        start = timeLabel(selection.startMinute); end = timeLabel(selection.endMinute)
        dial = ScheduleDial(); dial.start = selection.startMinute; dial.end = selection.endMinute
        dial.allowsEditing = !busy
        dial.setAccessibilityElement(true); dial.setAccessibilityRole(.slider)
        dial.setAccessibilityLabel(L10n.text("schedule"))
        size(dial, width: 263, height: 263)
        dial.changed = { [weak self] a, b in
            guard let self = self else { return }
            self.start.stringValue = L10n.clock(a)
            self.end.stringValue = L10n.clock(b)
            self.edited()
        }
        let from = column([label("start", secondary: true), start], spacing: 6)
        let until = column([label("end", secondary: true), end], spacing: 6)
        let times = column([from, until], spacing: 18)
        times.spacing = 24; times.alignment = AppPreferences.isRTL ? .trailing : .leading
        zone = NSComboBox()
        zone.addItems(withObjectValues: zones.map { $0 == "Etc/GMT-3" ? "UTC+03:00" : $0 })
        zone.completes = true; zone.numberOfVisibleItems = 12
        zone.stringValue = selection.timeZone == "Etc/GMT-3" ? "UTC+03:00" : selection.timeZone
        zone.target = self; zone.action = #selector(edited)
        zone.delegate = self
        zone.font = .systemFont(ofSize: 15)
        zone.isEnabled = !busy; zone.placeholderString = L10n.text("zonehelp")
        size(zone, width: 386, height: 30)
        active = label("active", size: 13, secondary: true)
        pending = label("pending", size: 13, secondary: true)
        pending.textColor = ShieldDesign.accent
        let scheduleHead = label("schedule", size: 19, weight: .semibold)
        let timeRow = NSStackView(views: AppPreferences.isRTL ? [dial, NSView(), times] : [times, NSView(), dial]); timeRow.spacing = 14; timeRow.alignment = .centerY
        timeRow.distribution = .fill
        let footnote = label("scheduleImmediate", size: 12, secondary: true)
        save = NightActionButton(title: L10n.text("applySchedule"), target: self, action: #selector(saveSchedule))
        save.isBordered = false
        save.isEnabled = !busy
        (save as? NightActionButton)?.emphasized = true
        applyFeedback = NSTextField(wrappingLabelWithString: "")
        applyFeedback.font = .systemFont(ofSize: 16, weight: .semibold)
        applyFeedback.isHidden = true
        let scheduleStack = column([scheduleHead, timeRow, label("timezone", weight: .medium),
                                    zone, active, pending, footnote, save, applyFeedback], spacing: 8)
        timeRow.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        active.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        pending.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        footnote.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        applyFeedback.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        let scheduleCard = SurfaceView()
        scheduleCard.wrap(scheduleStack)
        scheduleCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 530).isActive = true
        size(scheduleCard, height: 570)

        language = NSPopUpButton()
        for (_, name) in AppPreferences.languages { language.addItem(withTitle: name) }
        language.selectItem(at: AppPreferences.languages.firstIndex { $0.0 == AppPreferences.language } ?? 0)
        language.target = self; language.action = #selector(changeLanguage)
        accentPicker = NSPopUpButton()
        for accent in InterfaceAccent.allCases {
            accentPicker.addItem(withTitle: L10n.text(accent.labelKey))
            accentPicker.lastItem?.representedObject = accent.rawValue
        }
        accentPicker.selectItem(at: InterfaceAccent.allCases.firstIndex(of: AppPreferences.accent) ?? 0)
        accentPicker.target = self
        accentPicker.action = #selector(changeAccent)
        for picker in [language, accentPicker] { picker.controlSize = .large; size(picker, width: 234, height: 32) }
        testDuration = NSPopUpButton()
        testDuration.addItems(withTitles: [L10n.text("testShort"), L10n.text("testLong")])
        testDuration.selectItem(at: UserDefaults.standard.integer(forKey: "testDuration") == 600 ? 1 : 0)
        testDuration.target = self; testDuration.action = #selector(changeTestDuration)
        testDuration.isEnabled = !busy; testDuration.controlSize = .large
        size(testDuration, width: 234, height: 32)
        let preferences = column([label("appearance", size: 19, weight: .semibold),
                                  label("accent", secondary: true), accentPicker,
                                  label("language", secondary: true), language], spacing: 13)
        let preferencesCard = SurfaceView()
        preferencesCard.wrap(preferences)
        size(preferencesCard, width: 282, height: 217)

        let startTest = NightActionButton(title: L10n.text("testNow"), target: self, action: #selector(testClicked))
        startTest.isBordered = false; startTest.isEnabled = !busy
        startTest.emphasized = true
        testButton = startTest
        pairingButton = NightActionButton(title: L10n.text("pairSetUp"), target: self, action: #selector(pairAuthenticator))
        pairingButton.isBordered = false
        pairingButton.isEnabled = !busy
        startNowButton = NightActionButton(title: L10n.text("startNow"), target: self, action: #selector(startNow))
        startNowButton.isBordered = false
        startNowButton.isEnabled = !busy && marker()?.paused != false
        let protectionStack = column([label("protectionSection", size: 19, weight: .semibold),
                                      startNowButton, pairingButton], spacing: 12)
        let protectionCard = SurfaceView()
        protectionCard.wrap(protectionStack)
        size(protectionCard, width: 282, height: 169)
        var sideCards: [NSView] = [protectionCard, preferencesCard]
        if DistributionSettings.testControlsEnabled {
            let testCard = SurfaceView()
            testCard.wrap(column([label("testSection", size: 19, weight: .semibold),
                                  testDuration, testButton], spacing: 10))
            size(testCard, width: 282, height: 163)
            sideCards.append(testCard)
        }
        let side = column(sideCards, spacing: 14)
        let main = NSStackView(views: AppPreferences.isRTL ? [side, scheduleCard] : [scheduleCard, side])
        main.distribution = .fill
        main.spacing = 22; main.alignment = .top
        side.widthAnchor.constraint(equalToConstant: 282).isActive = true
        scheduleCard.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -304).isActive = true

        setupSurface = nil
        feedback = NSTextField(wrappingLabelWithString: "")
        feedback.font = .systemFont(ofSize: 13); feedback.textColor = .secondaryLabelColor
        feedback.alignment = AppPreferences.isRTL ? .right : .left
        let stack = column([header, main, feedback], spacing: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 50),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            main.widthAnchor.constraint(equalTo: stack.widthAnchor),
            feedback.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24)
        ])
        setupSurface?.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        updateLabels()
    }

    func show() {
        startObserving()
        if let active = marker(), !active.paused, active.mode == "shield" {
            testActive = true
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("local.nightlock.focus-shield"), object: nil, userInfo: nil, deliverImmediately: true)
            return
        }
        NSApp.setActivationPolicy(.regular)
        AppPreferences.applyAppearance()
        if window == nil { window = makeWindow(); window?.center() }
        let menu = NSMenu(); let item = NSMenuItem(); let submenu = NSMenu()
        submenu.addItem(withTitle: L10n.text("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = submenu; menu.addItem(item); NSApp.mainMenu = menu
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        refreshStatus()
    }
    func startObserving() {
        guard timer == nil else { return }
        let value = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStatus() }
        timer = value; RunLoop.main.add(value, forMode: .common)
    }
    deinit { timer?.invalidate() }
    func updateLabels() {
        if let value = config?.displaySchedule { active.stringValue = L10n.text("active", L10n.schedule(value)) }
        else { active.stringValue = "" }
        if let next = config?.pendingSchedule {
            pending.stringValue = L10n.text("pending", L10n.date(Date(timeIntervalSince1970: next.effectiveAt), zone: next.timeZone) + " · " + L10n.schedule(next.schedule))
        } else { pending.stringValue = "" }
    }
    @objc func refreshStatus() {
        guard !polling else { return }
        config = try? loadConfiguration(); updateLabels()
        if launching { status.stringValue = L10n.text("preparing"); return }
        if waitingForPermission {
            status.stringValue = L10n.text("permissionWaiting")
            if !checkingPermission && ProcessInfo.processInfo.systemUptime - lastPermissionCheck >= 2 {
                checkPermissionCapability { [weak self] result in self?.receivedPermissionCheck(result) }
            }
            return
        }
        guard let value = marker() else { status.stringValue = L10n.text("unknown"); return }
        startNowButton.isEnabled = value.paused && !busy
        if value.paused {
            let ended = testActive
            testActive = false
            status.stringValue = L10n.text(ended && DistributionSettings.testControlsEnabled ? "testEnded" : "off")
            testButton.title = L10n.text("testNow")
            if ended { show() }
            return
        }
        testActive = value.mode == "shield"
        testButton.title = L10n.text(testActive ? "cancelTest" : "testNow")
        polling = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let reply = try? request(["command": "status"])
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.polling = false
                if let reply = reply, reply.ok {
                    let key = reply.paused == true ? "testEnded" : value.mode == "shield"
                        ? (reply.inputReady == true ? "testRunning" : "preparing")
                        : (reply.blocked == true ? "blocked" : "on")
                    self.status.stringValue = L10n.text(key)
                } else { self.status.stringValue = L10n.text("unknown") }
            }
        }
    }
    func currentSelection() -> NightSchedule {
        let selected = zone.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return NightSchedule(startMinute: dial.start, endMinute: dial.end, timeZone: selected == "UTC+03:00" ? "Etc/GMT-3" : selected)
    }
    @objc func edited() {
        applyFeedback.isHidden = true
    }
    @objc func controlTextDidChange(_ notification: Notification) { edited() }
    @objc func changeLanguage() {
        UserDefaults.standard.set(AppPreferences.languages[language.indexOfSelectedItem].0, forKey: "interfaceLanguage")
        AppPreferences.broadcast()
        rebuild()
    }
    @objc func changeAccent() {
        guard let value = accentPicker.selectedItem?.representedObject as? String else { return }
        UserDefaults.standard.set(value, forKey: "interfaceAccent")
        AppPreferences.broadcast()
        pending.textColor = ShieldDesign.accent
        func redraw(_ view: NSView) {
            (view as? SurfaceView)?.updateSurface()
            view.needsDisplay = true
            for child in view.subviews { redraw(child) }
        }
        if let content = window?.contentView { redraw(content) }
    }
    @objc func changeTestDuration() {
        UserDefaults.standard.set(testDuration.indexOfSelectedItem == 1 ? 600 : 60, forKey: "testDuration")
    }
    @objc func pairAuthenticator() {
        guard !busy else { return }
        guard marker()?.paused == true else {
            feedback.stringValue = L10n.text("pairActive")
            return
        }
        pairing = true
        pairingButton.isEnabled = false
        testButton.isEnabled = false
        save.isEnabled = false
        startNowButton.isEnabled = false
        feedback.stringValue = L10n.text("pairWorking")
        PairingSetup.run { [weak self] key in
            guard let self else { return }
            self.pairing = false
            self.pairingButton.isEnabled = !self.busy
            self.testButton.isEnabled = !self.busy
            self.save.isEnabled = !self.busy
            self.startNowButton.isEnabled = !self.busy && marker()?.paused != false
            self.feedback.stringValue = L10n.text(key)
        }
    }
    func rebuild() {
        guard let window = window else { return }
        let selection = currentSelection()
        buildContent(window, selection: selection)
        show()
    }
    @objc func openPermissions() {
        waitingForPermission = true
        feedback.stringValue = L10n.text("permissionWaiting")
        checkingPermission = true
        // Ask from an independent GUI job, never from an IDE/Terminal responsibility chain.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let code = Self.permissionCommand("request-permissions")
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.checkingPermission = false
                self.lastPermissionCheck = 0
                if code != 0 { self.feedback.stringValue = L10n.text("permissionCheckFailed") }
            }
        }
    }
    static func permissionCommand(_ command: String) -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", installPath+"/manage.py", command]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        do { try process.run(); process.waitUntilExit(); return process.terminationStatus }
        catch { return nil }
    }
    func checkPermissionCapability(_ completion: @escaping (Bool?) -> Void) {
        checkingPermission = true
        lastPermissionCheck = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let code = Self.permissionCommand("check-permissions")
            let result: Bool? = code == 0 ? true : code == 2 ? false : nil
            DispatchQueue.main.async {
                self?.checkingPermission = false
                completion(result)
            }
        }
    }
    func receivedPermissionCheck(_ result: Bool?) {
        waitingForPermission = result != true
        if result == true {
            UserDefaults.standard.set(true, forKey: "setupCompleted")
            status.stringValue = L10n.text("off")
            feedback.stringValue = L10n.text("permissionReady")
        } else {
            feedback.stringValue = L10n.text(result == false ? "permissionWaiting" : "permissionCheckFailed")
        }
    }
    func setLaunching(_ value: Bool) {
        launching = value
        updateActionAvailability()
    }
    func updateActionAvailability() {
        testButton.isEnabled = !busy; save.isEnabled = !busy
        dial.allowsEditing = !busy; zone.isEnabled = !busy
        startNowButton.isEnabled = !busy && marker()?.paused != false
        pairingButton.isEnabled = !busy
        testDuration.isEnabled = !busy
    }
    @objc func testClicked() {
        guard DistributionSettings.testControlsEnabled, !busy, !checkingPermission else { return }
        if let current = marker(), !current.paused {
            guard current.mode == "shield" else { feedback.stringValue = L10n.text("testBusy"); return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = try? request(["command": "test_stop"])
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if result?.ok == true { self.testActive = false; self.show() }
                    else { self.feedback.stringValue = L10n.text("failed") }
                }
            }
            return
        }
        let selection = currentSelection()
        guard (try? selection.validate()) != nil, zones.contains(selection.timeZone) else {
            feedback.stringValue = L10n.text("invalid"); return
        }
        setLaunching(true)
        status.stringValue = L10n.text("preparing")
        checkPermissionCapability { [weak self] result in
            guard let self = self else { return }
            if result == true {
                self.waitingForPermission = false
                self.launchTest(selection)
            } else {
                self.setLaunching(false)
                self.receivedPermissionCheck(result)
                if result == false { self.requestAccess() }
            }
        }
    }
    func launchTest(_ selection: NightSchedule) {
        let duration = testDuration.indexOfSelectedItem == 1 ? 600 : 60
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "/usr/bin/python3 -I " + quote(installPath+"/manage.py")
            + " launch-test --start-minute \(selection.startMinute) --end-minute \(selection.endMinute) --time-zone " + quote(selection.timeZone)
            + " --duration \(duration)"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process(); let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \""+escaped+"\" with administrator privileges"]
            process.standardOutput = FileHandle.nullDevice; process.standardError = errors
            var success = false; var denied = false; var canceled = false
            do {
                try process.run()
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit(); success = process.terminationStatus == 0
                let message = String(data: data, encoding: .utf8) ?? ""
                denied = message.contains("macOS") || message.contains("Keyboard-filter permission")
                canceled = message.contains("-128")
            }
            catch { }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.setLaunching(false)
                if success {
                    UserDefaults.standard.set(true, forKey: "setupCompleted")
                    self.testActive = true
                    self.window?.orderOut(nil)
                    self.feedback.stringValue = ""
                } else if canceled { self.feedback.stringValue = L10n.text("canceled") }
                else if denied { self.waitingForPermission = true; self.requestAccess() }
                else { self.feedback.stringValue = L10n.text("testFailed") }
            }
        }
    }
    func requestAccess() {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("permissionTitle")
        alert.informativeText = L10n.text("permissionRepairText")
        alert.addButton(withTitle: L10n.text("grant"))
        alert.addButton(withTitle: L10n.text("cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.openPermissions() }
        }
    }
    @objc func saveSchedule() {
        guard !busy else { return }
        guard let selection = validatedSelection() else { return }
        persistSchedule(selection, activate: false)
    }

    @objc func startNow() {
        guard !busy, !checkingPermission, marker()?.paused != false,
              let selection = validatedSelection() else { return }
        setLaunching(true)
        status.stringValue = L10n.text("preparing")
        checkPermissionCapability { [weak self] result in
            guard let self else { return }
            self.setLaunching(false)
            if result == true {
                self.waitingForPermission = false
                self.persistSchedule(selection, activate: true)
            } else {
                self.receivedPermissionCheck(result)
                if result == false { self.requestAccess() }
            }
        }
    }

    func validatedSelection() -> NightSchedule? {
        let selection = currentSelection()
        guard (try? selection.validate()) != nil, zones.contains(selection.timeZone) else {
            showApplyFeedback("invalid", color: .systemOrange)
            return nil
        }
        return selection
    }

    func showApplyFeedback(_ key: String, color: NSColor) {
        applyFeedback.stringValue = L10n.text(key)
        applyFeedback.textColor = color
        applyFeedback.isHidden = false
    }

    func persistSchedule(_ selection: NightSchedule, activate: Bool) {
        saving = true
        updateActionAvailability()
        showApplyFeedback("saving", color: .secondaryLabelColor)
        let shellQuote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "/usr/bin/python3 -I " + shellQuote(installPath + "/manage.py")
            + " schedule --start-minute \(selection.startMinute) --end-minute \(selection.endMinute) --time-zone "
            + shellQuote(selection.timeZone) + " --target-uid \(getuid())" + (activate ? " --activate" : "")
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"" + escaped + "\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process(); let output = Pipe(); let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]; process.standardOutput = output; process.standardError = errors
            var success = false
            var canceled = false
            var denied = false
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let error = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                success = process.terminationStatus == 0 && response?["ok"] as? Bool == true
                let message = String(data: error, encoding: .utf8) ?? ""
                canceled = message.contains("-128")
                denied = message.contains("macOS")
            } catch { }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.saving = false
                self.updateActionAvailability()
                if success {
                    self.config = try? loadConfiguration(); self.updateLabels()
                    self.showApplyFeedback("allApplied", color: ShieldDesign.accent)
                    self.refreshStatus()
                } else {
                    self.showApplyFeedback(canceled ? "canceled" : (activate ? "startFailed" : "failed"), color: .systemOrange)
                    if activate && denied { self.requestAccess() }
                }
            }
        }
    }
}
