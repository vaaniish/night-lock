import AppKit
import ApplicationServices
import ServiceManagement

final class CanvasView: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let background = NSColor(srgbRed: 0.078, green: 0.098, blue: 0.099, alpha: 1)
        background.setFill()
        dirtyRect.fill()
    }
}

class SurfaceView: NSView {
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

final class DashboardController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let resultLifetime: TimeInterval = 1.2

    enum ScheduleOutcome: Equatable {
        case saved, canceled, permissionRequired, accessCheckFailed, failed
        case deferredUntil(TimeInterval)
    }

    enum ServiceSetupIssue: Equatable {
        case moveToApplications, canceled, failed, pauseRequired, pauseFailed

        var titleKey: String {
            switch self {
            case .moveToApplications: return "serviceSetupMoveTitle"
            case .canceled: return "serviceSetupCanceled"
            case .failed: return "serviceSetupFailed"
            case .pauseRequired: return "serviceSetupPauseTitle"
            case .pauseFailed: return "quitStopFailed"
            }
        }
    }

    private struct PairingStatus: Decodable {
        let paired: Bool
    }

    private struct ScheduleResponse: Decodable {
        let ok: Bool
        let deferredUntil: TimeInterval?
    }

    var window: NSWindow?
    var timer: Timer?
    var active = NSTextField(wrappingLabelWithString: "")
    var feedback = NSTextField(labelWithString: "")
    private var feedbackKey: String?
    private var feedbackValue: String?
    private var feedbackDeadline: TimeInterval?
    private var pendingScheduleResult: (outcome: ScheduleOutcome, isApply: Bool, duration: TimeInterval)?
    var start = NSTextField(labelWithString: "")
    var end = NSTextField(labelWithString: "")
    var duration = NSTextField(labelWithString: "")
    var language = NSPopUpButton()
    var accentPicker = NSPopUpButton()
    var testDuration = NSPopUpButton()
    let save = NightActionButton()
    let startNowButton = NightActionButton()
    var dial = ScheduleDial()
    var setupSurface: SurfaceView?
    var config: Configuration?
    var saving = false
    var launching = false
    var testActive = false
    let testButton = NightActionButton()
    let pairingButton = NightActionButton()
    private var settingsWindow: NSWindow?
    private(set) var pairingStatusLabel = NSTextField(labelWithString: "")
    private(set) var pairingStatusDot = NSImageView()
    var pairingOverlay: DashboardPairingOverlay?
    var busy: Bool {
        saving || launching || pairingOverlay != nil || uninstallSheetOpen || serviceSetupWorking || serviceSetupSheetOpen
    }
    private var authenticatorPaired: Bool?
    private var canManageAuthenticator: Bool {
        serviceSetupRequirement == .ready && !busy && !checkingPermission && !accessSheetOpen
    }
    private(set) var accessReady = false
    var waitingForPermission = false
    var checkingPermission = false
    var lastPermissionCheck: TimeInterval = 0
    private var startedInitialAccessCheck = false
    private var accessSheetOpen = false
    private var uninstallSheetOpen = false
    private var uninstallInProgress = false
    private var technicalFilterPaused = false
    private var serviceSetupRequirement = ServiceBootstrap.Requirement.ready
    private var startedInitialServiceSetup = false
    private var serviceSetupWorking = false
    private var serviceSetupSheetOpen = false
    var readServiceSetupRequirement: () -> ServiceBootstrap.Requirement = ServiceBootstrap.requirement
    var runServiceSetup: (ServiceBootstrap.Requirement, @escaping (ServiceBootstrap.Outcome) -> Void) -> Void = ServiceBootstrap.run
    var presentServiceSetupSheet: (NSWindow, ServiceSetupIssue, @escaping (Bool) -> Void) -> Void = DashboardController.presentSetupSheet
    var runPermissionHelper: (String, @escaping (Int32?) -> Void) -> Void = DashboardController.runPermissionCommand
    var runScheduleHelper: (String, @escaping (ScheduleOutcome) -> Void) -> Void = DashboardController.runScheduleCommand
    var keepServiceOnQuit: () -> Bool = { AppPreferences.keepServiceOnQuit }
    var terminateDashboard: () -> Void = { NSApp.terminate(nil) }
    var readServiceAutoStart: () -> Bool? = {
        (try? loadConfiguration()).map { $0.serviceAutoStart ?? true }
    }
    var presentAccessSheet: (NSWindow, @escaping (Bool) -> Void) -> Void = DashboardController.presentPermissionSheet
    var presentUninstallSheet: (NSWindow, @escaping (Bool) -> Void) -> Void = DashboardController.presentDeletionSheet
    var runAuthenticatorEnrollment: DashboardPairingOverlay.SubmitCode = PairingSetup.runInline
    var runAuthenticatorRemoval: DashboardPairingOverlay.VerifyCode = PairingSetup.runRemoval
    var readRuntime: () -> Marker? = marker
    var readAuthenticatorPaired: () -> Bool? = {
        guard let data = try? secureData(installPath + "/pairing.json") else { return nil }
        return (try? JSONDecoder().decode(PairingStatus.self, from: data))?.paired
    }
    var canShowScheduleResult: (NSWindow?) -> Bool = {
        NSApp.isActive && $0?.isKeyWindow == true && $0?.isVisible == true && $0?.attachedSheet == nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let loginItem = SMAppService.mainApp
        if loginItem.status == .enabled || loginItem.status == .requiresApproval {
            try? loginItem.unregister()
        }
        show()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        updateScheduleResultPresentation()
        syncAccentPreference()
        if let settingsWindow, settingsWindow.isVisible {
            (settingsWindow.contentViewController as? LifecycleSettingsViewController)?.refreshAutoStart()
        }
        if startedInitialAccessCheck && !waitingForPermission && pendingScheduleResult == nil {
            refreshDashboardAccess()
        }
    }
    func windowDidBecomeKey(_ notification: Notification) { updateScheduleResultPresentation() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        canCloseDashboard ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { canCloseDashboard }
    private var canCloseDashboard: Bool {
        pairingOverlay?.isSubmitting != true && !uninstallSheetOpen && !uninstallInProgress
            && !serviceSetupWorking && !serviceSetupSheetOpen
    }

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
    func horizontal(_ views: [NSView], spacing: CGFloat, alignment: NSLayoutConstraint.Attribute = .bottom) -> NSStackView {
        let stack = NSStackView(views: AppPreferences.isRTL ? Array(views.reversed()) : views)
        stack.orientation = .horizontal
        stack.userInterfaceLayoutDirection = .leftToRight
        stack.alignment = alignment
        stack.spacing = spacing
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
        authenticatorPaired = readAuthenticatorPaired()
        let value = config?.displaySchedule
            ?? NightSchedule(startMinute: 1380, endMinute: 480, timeZone: NightSchedule.systemTimeZone)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "NightLock"; window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = window.frame.size
        window.maxSize = window.frame.size
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildContent(window, selection: value)
        return window
    }

    func buildContent(_ window: NSWindow, selection: NightSchedule) {
        for button in [save, startNowButton, testButton, pairingButton] { button.removeFromSuperview() }
        let content = CanvasView()
        window.contentView = content
        content.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight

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
            self.updateDuration()
            self.edited()
        }
        let from = column([label("start", secondary: true), start], spacing: 4)
        let until = column([label("end", secondary: true), end], spacing: 4)
        from.alignment = AppPreferences.isRTL ? .trailing : .leading
        until.alignment = AppPreferences.isRTL ? .leading : .trailing
        let timeRow = NSStackView(views: AppPreferences.isRTL ? [until, NSView(), from] : [from, NSView(), until])
        timeRow.userInterfaceLayoutDirection = .leftToRight
        timeRow.spacing = 14
        timeRow.alignment = .top
        timeRow.distribution = .fill
        duration = NSTextField(labelWithString: "")
        duration.font = .systemFont(ofSize: 17, weight: .semibold)
        duration.textColor = .secondaryLabelColor
        updateDuration()
        active = label("appliedSchedule", size: 13, weight: .medium, secondary: true)
        active.isSelectable = true
        active.alignment = .center
        size(timeRow, width: 380)
        let scheduleStack = column([active, timeRow, dial, duration], spacing: 8)
        scheduleStack.alignment = .centerX
        scheduleStack.detachesHiddenViews = true
        let scheduleCard = SurfaceView(inset: 18)
        scheduleCard.wrap(scheduleStack)

        save.title = L10n.text("applySchedule")
        save.target = self
        save.action = #selector(saveSchedule)
        save.isBordered = false
        save.isEnabled = !busy
        startNowButton.title = L10n.text("startNow")
        startNowButton.target = self
        startNowButton.action = #selector(startNow)
        startNowButton.isBordered = false
        startNowButton.isEnabled = false
        let actions = horizontal([save, startNowButton], spacing: 10)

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
        for picker in [language, accentPicker] { picker.controlSize = .large; size(picker, width: 140, height: 32) }
        testDuration = NSPopUpButton()
        testDuration.addItems(withTitles: [L10n.text("testShort"), L10n.text("testLong")])
        testDuration.selectItem(at: UserDefaults.standard.integer(forKey: "testDuration") == 600 ? 1 : 0)
        testDuration.target = self; testDuration.action = #selector(changeTestDuration)
        testDuration.isEnabled = !busy; testDuration.controlSize = .large
        size(testDuration, width: 140, height: 32)
        testButton.title = L10n.text(testActive ? "cancelTest" : "testNow")
        testButton.target = self
        testButton.action = #selector(testClicked)
        testButton.isBordered = false
        pairingButton.title = L10n.text("authenticator")
        pairingButton.target = self
        pairingButton.action = #selector(pairAuthenticator(_:))
        pairingButton.isBordered = false
        pairingButton.image = AuthenticatorPresentation.qrIcon
        pairingButton.imagePosition = AppPreferences.isRTL ? .imageRight : .imageLeft
        pairingButton.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight
        pairingButton.bezelStyle = .rounded
        pairingButton.controlSize = .large
        pairingStatusLabel = NSTextField(labelWithString: "")
        pairingStatusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        pairingStatusLabel.alignment = AppPreferences.isRTL ? .right : .left
        pairingStatusLabel.lineBreakMode = .byTruncatingTail
        pairingStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pairingStatusDot = NSImageView()
        pairingStatusDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .regular))
        pairingStatusDot.setAccessibilityElement(false)
        size(pairingStatusDot, width: 8, height: 8)
        let pairingStatus = horizontal([pairingStatusDot, pairingStatusLabel], spacing: 6, alignment: .centerY)
        let authenticator = column([pairingStatus, pairingButton], spacing: 5)
        let appearance = horizontal([column([label("accent", size: 13, secondary: true), accentPicker], spacing: 5),
                                     column([label("language", size: 13, secondary: true), language], spacing: 5),
                                     authenticator], spacing: 12)
        let controls = horizontal([actions, NSView(), appearance], spacing: 16)

        feedback = NSTextField(labelWithString: "")
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        feedback.lineBreakMode = .byTruncatingTail
        feedback.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        feedback.widthAnchor.constraint(lessThanOrEqualToConstant: 440).isActive = true
        let testControls = horizontal([label("testSection", size: 13, secondary: true),
                                       testDuration, testButton, NSView(), feedback], spacing: 10, alignment: .centerY)
        let controlsContent = column([controls, testControls], spacing: 12)
        controls.widthAnchor.constraint(equalTo: controlsContent.widthAnchor).isActive = true
        testControls.widthAnchor.constraint(equalTo: controlsContent.widthAnchor).isActive = true
        let controlsCard = SurfaceView(inset: 18)
        controlsCard.wrap(controlsContent)

        setupSurface = nil
        let stack = column([scheduleCard, controlsCard], spacing: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 42),
            scheduleCard.widthAnchor.constraint(equalTo: stack.widthAnchor),
            controlsCard.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -18)
        ])
        setupSurface?.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        window.initialFirstResponder = dial
        updateLabels()
        renderFeedback()
        updateActionAvailability()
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
        NSApp.mainMenu = Self.makeMainMenu(accessTarget: self)
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        refreshStatus()
        beginServiceSetupOnOpen()
    }

    static func makeMainMenu(accessTarget: DashboardController? = nil) -> NSMenu {
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        let settings = applicationMenu.addItem(withTitle: L10n.text("lifecycleSettings") + "…",
                                               action: #selector(showLifecycleSettings), keyEquivalent: ",")
        settings.target = accessTarget
        let access = applicationMenu.addItem(withTitle: L10n.text("configureAccess"),
                                             action: #selector(configureAccess), keyEquivalent: "")
        access.target = accessTarget
        let service = applicationMenu.addItem(withTitle: L10n.text("serviceSetupMenu"),
                                              action: #selector(configureService), keyEquivalent: "")
        service.target = accessTarget
        service.isHidden = accessTarget?.serviceSetupRequirement == .ready || accessTarget == nil
        let uninstall = applicationMenu.addItem(withTitle: L10n.text("uninstallMenu"),
                                                action: #selector(requestUninstall), keyEquivalent: "")
        uninstall.target = accessTarget
        applicationMenu.addItem(.separator())
        let quit = applicationMenu.addItem(withTitle: L10n.text("quit"), action: #selector(quitRequested), keyEquivalent: "q")
        quit.target = accessTarget
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)

        let editTitle = L10n.text("editMenu")
        let editItem = NSMenuItem(title: editTitle, action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: editTitle)
        editMenu.addItem(withTitle: L10n.text("cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.text("copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.text("paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.text("selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        return menu
    }

    @objc func showLifecycleSettings() {
        guard serviceSetupRequirement == .ready, !busy, !accessSheetOpen else { return }
        let settings = prepareSettingsWindow()
        (settings.contentViewController as? LifecycleSettingsViewController)?.refreshAutoStart()
        settings.makeKeyAndOrderFront(nil)
    }

    func prepareSettingsWindow() -> NSWindow {
        if let settingsWindow { return settingsWindow }
        let content = makeLifecycleSettingsContent()
        let settings = NSWindow(contentViewController: content)
        settings.title = L10n.text("lifecycleSettings")
        settings.styleMask = [.titled, .closable]
        settings.tabbingMode = .disallowed
        settings.delegate = self
        settings.isReleasedWhenClosed = false
        settings.setContentSize(content.preferredContentSize)
        settings.center()
        settingsWindow = settings
        return settings
    }

    private func makeLifecycleSettingsContent() -> LifecycleSettingsViewController {
        LifecycleSettingsViewController(readAutoStart: readServiceAutoStart) { [weak self] enabled, completion in
            guard let self, self.serviceSetupRequirement == .ready, !self.busy else { completion(.failed); return }
            self.setLaunching(true)
            self.runScheduleHelper("service-autostart \(enabled ? "--enable" : "--disable")") { [weak self] result in
                self?.setLaunching(false)
                completion(result)
            }
        }
    }

    @objc func quitRequested() {
        guard !saving, !launching, canCloseDashboard, !accessSheetOpen else { return }
        guard serviceSetupRequirement == .ready || serviceSetupRequirement == .update,
              !keepServiceOnQuit(), readRuntime()?.paused == false else {
            terminateDashboard()
            return
        }
        setLaunching(true)
        runScheduleHelper("stop --target-uid \(getuid()) --json") { [weak self] result in
            guard let self else { return }
            self.setLaunching(false)
            if result == .saved { self.terminateDashboard() }
            else if result != .canceled { self.showFeedback("quitStopFailed") }
        }
    }

    @objc func requestUninstall() {
        guard serviceSetupRequirement == .ready, !busy, !accessSheetOpen, !uninstallSheetOpen, !checkingPermission,
              let host = NSApp.keyWindow ?? window, host.attachedSheet == nil else { return }
        uninstallSheetOpen = true
        updateActionAvailability()
        presentUninstallSheet(host) { [weak self, weak host] confirmed in
            guard let self else { return }
            self.uninstallSheetOpen = false
            guard confirmed else { self.updateActionAvailability(); return }
            self.showFeedback(nil)
            self.uninstallInProgress = true
            self.setLaunching(true)
            self.runScheduleHelper("uninstall --target-uid \(getuid()) --json") { [weak self] result in
                guard let self else { return }
                self.uninstallInProgress = false
                self.setLaunching(false)
                if result == .saved { self.terminateDashboard() }
                else if result != .canceled {
                    self.showFeedback("uninstallFailed")
                    if let host, host !== self.window, host.isVisible {
                        let alert = NSAlert()
                        alert.messageText = L10n.text("uninstallFailed")
                        alert.beginSheetModal(for: host)
                    }
                }
            }
        }
    }

    static func presentDeletionSheet(_ window: NSWindow, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("uninstallTitle")
        alert.informativeText = L10n.text("uninstallDescription")
        alert.addButton(withTitle: L10n.text("cancel"))
        alert.addButton(withTitle: L10n.text("uninstallConfirm")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { completion($0 == .alertSecondButtonReturn) }
    }
    func startObserving() {
        guard timer == nil else { return }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(accentPreferenceChanged(_:)),
            name: AppPreferences.changed, object: nil)
        let value = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStatus() }
        timer = value; RunLoop.main.add(value, forMode: .common)
    }
    deinit {
        timer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
    }
    func updateLabels() {
        let applied: String
        if let config, config.scheduleConfigured == true {
            applied = L10n.text("appliedSchedule", L10n.schedule(config.displaySchedule))
        } else {
            applied = ""
        }
        if active.stringValue != applied { active.stringValue = applied }
        active.isHidden = applied.isEmpty
    }
    @objc func refreshStatus() {
        config = try? loadConfiguration()
        refreshAuthenticatorStatus()
        updateLabels()
        if waitingForPermission && !checkingPermission && !busy && !accessSheetOpen
            && ProcessInfo.processInfo.systemUptime - lastPermissionCheck >= 2 {
            checkPermissionCapability { [weak self] result in self?.receivedPermissionCheck(result) }
        }
        let previousTest = testActive
        let value = readRuntime()
        if let deadline = feedbackDeadline, Date().timeIntervalSince1970 >= deadline { showFeedback(nil) }
        let filterPaused = value?.paused == true && value?.reason == "filter_unavailable"
        if filterPaused != technicalFilterPaused {
            technicalFilterPaused = filterPaused
            if filterPaused && feedbackDeadline == nil { showFeedback(nil) }
            else { renderFeedback() }
        }
        testActive = value?.paused == false && value?.mode == "shield"
        testButton.title = L10n.text(testActive ? "cancelTest" : "testNow")
        updateStartAvailability()
        updateScheduleResultPresentation()
        if previousTest && !testActive && value?.paused == true {
            show()
            if !testButton.isWorking { testButton.showResult(.success, accessibility: "testEnded") }
        }
    }
    func currentSelection() -> NightSchedule {
        NightSchedule(startMinute: dial.start, endMinute: dial.end, timeZone: NightSchedule.systemTimeZone)
    }
    func updateDuration() {
        let time = L10n.clock(CircularTime.wrap(dial.end - dial.start))
        duration.stringValue = "\(L10n.text("duration")) · \(time)"
    }
    func updateStartAvailability(at now: Date = Date()) {
        let applied = config?.displaySchedule
        let eligible = config?.scheduleConfigured == true && applied?.startMinute == dial.start
            && applied?.endMinute == dial.end && applied?.isBlocked(at: now) == true
        startNowButton.isEnabled = serviceSetupRequirement == .ready
            && eligible && accessReady && !testActive && !busy && !checkingPermission
    }
    @objc func edited() {
        pendingScheduleResult = nil
        save.actionState = .idle
        startNowButton.actionState = .idle
        showFeedback(nil)
        updateStartAvailability()
    }
    @objc func changeLanguage() {
        let index = language.indexOfSelectedItem
        guard AppPreferences.languages.indices.contains(index), let window = language.window else { return }
        AppPreferences.saveLanguage(AppPreferences.languages[index].0)
        NSApp.mainMenu = Self.makeMainMenu(accessTarget: self)
        refreshPreferences(in: window)
        if let settingsWindow {
            settingsWindow.title = L10n.text("lifecycleSettings")
            let content = makeLifecycleSettingsContent()
            settingsWindow.contentViewController = content
            content.updateWindowSize()
        }
    }
    @objc func changeAccent() {
        guard let name = accentPicker.selectedItem?.representedObject as? String,
              let accent = InterfaceAccent(rawValue: name), let window = accentPicker.window else { return }
        AppPreferences.saveAccent(accent)
        refreshPreferences(in: window)
        (settingsWindow?.contentView as? SurfaceView)?.updateSurface()
    }

    @objc private func accentPreferenceChanged(_ notification: Notification) {
        syncAccentPreference()
    }

    private func syncAccentPreference() {
        guard let content = window?.contentView else { return }
        UserDefaults.standard.synchronize()
        let accent = AppPreferences.accent.rawValue
        guard accentPicker.selectedItem?.representedObject as? String != accent,
              let item = accentPicker.itemArray.first(where: { $0.representedObject as? String == accent }) else { return }
        accentPicker.select(item)
        func redraw(_ view: NSView) {
            (view as? SurfaceView)?.updateSurface()
            view.needsDisplay = true
            for child in view.subviews { redraw(child) }
        }
        redraw(content)
        if let settings = settingsWindow?.contentView { redraw(settings) }
    }
    private func refreshPreferences(in window: NSWindow) {
        let selection = currentSelection()
        let handle = dial.selected
        buildContent(window, selection: selection)
        dial.selected = handle
    }
    func showFeedback(_ key: String?, value: String? = nil, deadline: TimeInterval? = nil) {
        feedbackKey = key
        feedbackValue = value
        feedbackDeadline = deadline ?? (technicalFilterPaused && key != nil ? Date().timeIntervalSince1970 + 5 : nil)
        renderFeedback()
    }
    private func renderFeedback() {
        let message = feedbackKey.map { L10n.text($0, feedbackValue) }
            ?? (technicalFilterPaused ? L10n.text("technicalFilterPause") : "")
        feedback.stringValue = message
        feedback.toolTip = message.isEmpty ? nil : message
        feedback.isHidden = message.isEmpty
    }
    @objc func changeTestDuration() {
        UserDefaults.standard.set(testDuration.indexOfSelectedItem == 1 ? 600 : 60, forKey: "testDuration")
    }
    @objc func pairAuthenticator(_ sender: NSButton) {
        guard canManageAuthenticator, let window = sender.window else { return }
        refreshAuthenticatorStatus()
        guard let paired = authenticatorPaired else { return }
        do {
            try showAuthenticatorOverlay(in: window, paired: paired)
        } catch {
            pairingButton.showResult(.failure, accessibility: "pairFailed")
            showFeedback("pairFailed")
        }
    }

    private func showAuthenticatorOverlay(in window: NSWindow, paired: Bool) throws {
        guard let content = window.contentView else { return }
        if let runtime = readRuntime(), !runtime.paused, runtime.mode != "production" {
            pairingButton.showResult(.failure, accessibility: "pairManageActive")
            showFeedback("pairManageActive")
            return
        }
        let previousFocus = window.firstResponder
        let completion: (String?) -> Void = { [weak self, weak window, weak previousFocus] result in
            guard let self else { return }
            self.pairingOverlay?.removeFromSuperview()
            self.pairingOverlay = nil
            if result == "pairDone" { self.authenticatorPaired = true }
            if result == "pairRemoved" { self.authenticatorPaired = false }
            self.updateActionAvailability()
            switch result {
            case "pairDone": self.pairingButton.showResult(.success, accessibility: result)
            case "pairRemoved": self.pairingButton.showResult(.removed, accessibility: result)
            default: break
            }
            guard let window else { return }
            if !window.makeFirstResponder(previousFocus) { window.makeFirstResponder(self.dial) }
        }
        let overlay = paired
            ? DashboardPairingOverlay(frame: content.bounds, removeWithCode: runAuthenticatorRemoval, completion: completion)
            : try DashboardPairingOverlay(frame: content.bounds, submitCode: runAuthenticatorEnrollment, completion: completion)
        overlay.shouldSubmit = { [weak self, weak overlay] in
            guard let self, let overlay, self.pairingOverlay === overlay else { return false }
            self.refreshAuthenticatorStatus()
            return self.authenticatorPaired == paired && self.pairingOverlay === overlay
        }
        pairingOverlay = overlay
        pendingScheduleResult = nil
        pairingButton.actionState = .idle
        showFeedback(nil)
        updateActionAvailability()
        overlay.autoresizingMask = [.width, .height]
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        overlay.focusCodeEntry()
    }
    func beginServiceSetupOnOpen() {
        guard window != nil, !startedInitialServiceSetup else { return }
        startedInitialServiceSetup = true
        configureService()
    }

    @objc func configureService() {
        guard let window, window.attachedSheet == nil, !busy, !checkingPermission, !accessSheetOpen else { return }
        updateServiceSetupRequirement(readServiceSetupRequirement())
        switch serviceSetupRequirement {
        case .ready:
            beginAccessSetupOnOpen()
        case .moveToApplications:
            showServiceSetupIssue(.moveToApplications)
        case .install, .update:
            setServiceSetupWorking(true)
            runServiceSetup(serviceSetupRequirement) { [weak self] outcome in
                self?.finishServiceSetup(outcome)
            }
        }
    }

    private func updateServiceSetupRequirement(_ requirement: ServiceBootstrap.Requirement) {
        serviceSetupRequirement = requirement
        if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.action == #selector(configureService) }),
           item.target === self {
            item.isHidden = requirement == .ready
        }
        updateActionAvailability()
    }

    private func setServiceSetupWorking(_ working: Bool) {
        serviceSetupWorking = working
        updateActionAvailability()
    }

    private func finishServiceSetup(_ outcome: ServiceBootstrap.Outcome) {
        setServiceSetupWorking(false)
        switch outcome {
        case .completed:
            updateServiceSetupRequirement(readServiceSetupRequirement())
            guard serviceSetupRequirement == .ready else { showServiceSetupIssue(.failed); return }
            showFeedback(nil)
            refreshStatus()
            beginAccessSetupOnOpen()
        case .canceled:
            showServiceSetupIssue(.canceled)
        case .pauseRequired:
            showServiceSetupIssue(.pauseRequired)
        case .failed:
            showServiceSetupIssue(.failed)
        }
    }

    private func showServiceSetupIssue(_ issue: ServiceSetupIssue) {
        guard let window else { return }
        showFeedback(issue.titleKey)
        serviceSetupSheetOpen = true
        updateActionAvailability()
        presentServiceSetupSheet(window, issue) { [weak self] confirmed in
            guard let self else { return }
            self.serviceSetupSheetOpen = false
            self.updateActionAvailability()
            guard confirmed else { return }
            switch issue {
            case .moveToApplications: self.terminateDashboard()
            case .pauseRequired, .pauseFailed: self.pauseForServiceSetup()
            case .canceled, .failed: self.configureService()
            }
        }
    }

    private func pauseForServiceSetup() {
        setServiceSetupWorking(true)
        runScheduleHelper("stop --target-uid \(getuid()) --json") { [weak self] outcome in
            guard let self else { return }
            self.setServiceSetupWorking(false)
            if outcome == .saved { self.configureService() }
            else if outcome != .canceled { self.showServiceSetupIssue(.pauseFailed) }
        }
    }

    static func presentSetupSheet(_ window: NSWindow, issue: ServiceSetupIssue, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.text(issue.titleKey)
        switch issue {
        case .moveToApplications:
            alert.informativeText = L10n.text("serviceSetupMoveDescription")
            alert.addButton(withTitle: L10n.text("quit"))
        case .pauseRequired:
            alert.informativeText = L10n.text("serviceSetupPauseDescription")
            alert.addButton(withTitle: L10n.text("serviceSetupPauseAction"))
        case .canceled, .failed, .pauseFailed:
            alert.addButton(withTitle: L10n.text("serviceSetupRetry"))
        }
        if issue != .moveToApplications {
            alert.addButton(withTitle: L10n.text("accessLater"))
        }
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn)
        }
    }

    func beginAccessSetupOnOpen() {
        guard serviceSetupRequirement == .ready, window != nil, !startedInitialAccessCheck else { return }
        startedInitialAccessCheck = true
        refreshDashboardAccess(offerSetup: true)
    }

    @objc func configureAccess() {
        refreshDashboardAccess(offerSetup: true)
    }

    private func refreshDashboardAccess(offerSetup: Bool = false) {
        guard serviceSetupRequirement == .ready,
              window != nil, !busy, !testActive, !checkingPermission, !accessSheetOpen else { return }
        checkPermissionCapability { [weak self] result in
            guard let self else { return }
            self.receivedPermissionCheck(result)
            if result == false && offerSetup { self.requestAccess() }
        }
    }

    func openPermissions() {
        waitingForPermission = true
        checkingPermission = true
        updateActionAvailability()
        runPermissionHelper("request-permissions") { [weak self] code in
            guard let self else { return }
            self.checkingPermission = false
            self.lastPermissionCheck = 0
            if code != 0 {
                self.waitingForPermission = false
                self.showFeedback("permissionCheckFailed")
            }
            self.updateActionAvailability()
        }
    }

    static func runPermissionCommand(_ command: String, completion: @escaping (Int32?) -> Void) {
        // The installed helper probes from an independent launchd job in the GUI session.
        DispatchQueue.global(qos: .userInitiated).async {
            let code = permissionCommand(command)
            DispatchQueue.main.async { completion(code) }
        }
    }

    static func permissionCommand(_ command: String) -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: installedPython)
        process.arguments = ["-I", installPath+"/manage.py", command]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        do { try process.run(); process.waitUntilExit(); return process.terminationStatus }
        catch { return nil }
    }
    func checkPermissionCapability(_ completion: @escaping (Bool?) -> Void) {
        checkingPermission = true
        lastPermissionCheck = ProcessInfo.processInfo.systemUptime
        updateActionAvailability()
        runPermissionHelper("check-permissions") { [weak self] code in
            self?.checkingPermission = false
            completion(code == 0 ? true : code == 2 ? false : nil)
        }
    }
    func receivedPermissionCheck(_ result: Bool?, displayFailure: Bool = true) {
        accessReady = result == true
        if result == true {
            waitingForPermission = false
            if ["permissionCheckFailed", "accessRequiredToApply"].contains(feedbackKey ?? "") { showFeedback(nil) }
            UserDefaults.standard.set(true, forKey: "setupCompleted")
        } else if result == nil {
            waitingForPermission = false
            if displayFailure { showFeedback("permissionCheckFailed") }
        }
        updateActionAvailability()
    }
    func setLaunching(_ value: Bool) {
        launching = value
        updateActionAvailability()
    }
    func updateActionAvailability() {
        let ready = serviceSetupRequirement == .ready && accessReady && !checkingPermission && !accessSheetOpen
        testButton.isEnabled = !busy && (ready || testActive)
        save.isEnabled = !busy && ready
        if serviceSetupRequirement != .ready {
            save.toolTip = L10n.text("serviceSetupMenu")
        } else {
            save.toolTip = accessReady ? L10n.text("scheduleNextDay") + " " + L10n.text("scheduleStartNowHint")
                : L10n.text("accessRequiredToApply")
        }
        save.setAccessibilityHelp(save.toolTip)
        dial.allowsEditing = !busy
        updateStartAvailability()
        updateAuthenticatorAvailability()
        testDuration.isEnabled = !busy
        language.isEnabled = !busy
        accentPicker.isEnabled = !busy
    }
    private func updateAuthenticatorAvailability() {
        pairingButton.isEnabled = canManageAuthenticator && authenticatorPaired != nil
        pairingButton.idleIconColor = authenticatorPaired == true ? NightActionButton.successColor : nil
        let (key, color) = AuthenticatorPresentation.status(for: authenticatorPaired)
        let status = L10n.text(key)
        if pairingStatusLabel.stringValue != status { pairingStatusLabel.stringValue = status }
        pairingStatusLabel.textColor = color
        pairingStatusDot.contentTintColor = color
        pairingStatusLabel.toolTip = status
        pairingButton.toolTip = status
        pairingButton.setAccessibilityHelp(status)
    }
    private func refreshAuthenticatorStatus() {
        guard pairingOverlay?.isSubmitting != true else { return }
        let paired = readAuthenticatorPaired()
        if authenticatorPaired != paired {
            authenticatorPaired = paired
            updateAuthenticatorAvailability()
        }
        guard let overlay = pairingOverlay else { return }
        if let paired, paired != overlay.isRemoval {
            overlay.dismiss()
        } else {
            overlay.isOperationAvailable = paired != nil
        }
    }
    @objc func testClicked() {
        guard testButton.isEnabled else { return }
        showFeedback(nil)
        if let current = marker(), !current.paused {
            guard current.mode == "shield" else {
                testButton.showResult(.failure, accessibility: "testBusy")
                return
            }
            testButton.setActionState(.working, accessibility: "preparing")
            setLaunching(true)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = try? request(["command": "test_stop"])
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.setLaunching(false)
                    if result?.ok == true {
                        self.testActive = false
                        self.show()
                        self.testButton.showResult(.success, accessibility: "testEnded")
                    } else {
                        self.testButton.showResult(.failure, accessibility: "testStopFailed")
                    }
                }
            }
            return
        }
        let selection = currentSelection()
        guard (try? selection.validate()) != nil else {
            testButton.showResult(.failure, accessibility: "invalid")
            return
        }
        testButton.setActionState(.working, accessibility: "preparing")
        setLaunching(true)
        checkPermissionCapability { [weak self] result in
            guard let self = self else { return }
            if result == true {
                self.waitingForPermission = false
                self.launchTest(selection)
            } else {
                self.setLaunching(false)
                self.receivedPermissionCheck(result, displayFailure: false)
                self.testButton.showResult(.failure,
                    accessibility: result == false ? "accessRequiredToApply" : "permissionCheckFailed")
                if result == false { self.requestAccess() }
            }
        }
    }
    func launchTest(_ selection: NightSchedule) {
        let duration = testDuration.indexOfSelectedItem == 1 ? 600 : 60
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = quote(installedPython) + " -I " + quote(installPath+"/manage.py")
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
                canceled = message.contains("(-128)")
            }
            catch { }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.setLaunching(false)
                if success {
                    UserDefaults.standard.set(true, forKey: "setupCompleted")
                    self.testActive = true
                    self.testButton.showResult(.success, accessibility: "testRunning")
                    self.window?.orderOut(nil)
                } else if canceled {
                    self.testButton.actionState = .idle
                } else {
                    let key = denied ? "accessRequiredToApply" : "testFailed"
                    self.testButton.showResult(.failure, accessibility: key)
                    if denied {
                        self.receivedPermissionCheck(false, displayFailure: false)
                        self.requestAccess()
                    }
                }
            }
        }
    }
    func requestAccess() {
        guard let window, !accessSheetOpen else { return }
        accessSheetOpen = true
        updateActionAvailability()
        presentAccessSheet(window) { [weak self] granted in
            guard let self else { return }
            self.accessSheetOpen = false
            if granted { self.openPermissions() }
            else {
                self.waitingForPermission = false
                self.updateActionAvailability()
            }
        }
    }

    static func presentPermissionSheet(_ window: NSWindow, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.text("accessOnboardingTitle")
        alert.informativeText = L10n.text("accessOnboardingText")
        alert.addButton(withTitle: L10n.text("openAccessibility"))
        alert.addButton(withTitle: L10n.text("accessLater"))
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn)
        }
    }
    @objc func saveSchedule() {
        guard save.isEnabled else { return }
        let selection = currentSelection()
        guard (try? selection.validate()) != nil else {
            save.showResult(.failure, accessibility: "invalid")
            showFeedback("invalid")
            return
        }
        let command = "schedule --start-minute \(selection.startMinute) --end-minute \(selection.endMinute)"
            + " --target-uid \(getuid()) --arm"
        authorizeScheduleAction(command, applyingSchedule: true)
    }

    @objc func startNow() {
        updateStartAvailability()
        guard startNowButton.isEnabled else { return }
        authorizeScheduleAction("start-now --target-uid \(getuid())", applyingSchedule: false)
    }

    func authorizeScheduleAction(_ command: String, applyingSchedule: Bool) {
        pendingScheduleResult = nil
        showFeedback(nil)
        (applyingSchedule ? save : startNowButton).setActionState(.working,
            accessibility: applyingSchedule ? "saving" : "startNow")
        setLaunching(true)
        checkPermissionCapability { [weak self] result in
            guard let self else { return }
            if result == true {
                self.waitingForPermission = false
                self.performScheduleCommand(command, applyingSchedule: applyingSchedule)
            } else {
                self.finishScheduleAction(result == false ? .permissionRequired : .accessCheckFailed,
                                          applyingSchedule: applyingSchedule)
            }
        }
    }

    func showScheduleSaved(dismissAfter interval: TimeInterval = DashboardController.resultLifetime) {
        pendingScheduleResult = nil
        showFeedback(nil)
        save.showResult(.success, accessibility: "scheduleSaved", for: interval)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func performScheduleCommand(_ arguments: String, applyingSchedule: Bool) {
        saving = true
        launching = false
        updateActionAvailability()
        runScheduleHelper(arguments) { [weak self] result in
            self?.finishScheduleAction(result, applyingSchedule: applyingSchedule)
        }
    }

    func updateScheduleResultPresentation() {
        guard let result = pendingScheduleResult, canShowScheduleResult(window) else { return }
        pendingScheduleResult = nil
        let button = result.isApply ? save : startNowButton
        switch result.outcome {
        case .saved:
            button.showResult(.success, accessibility: result.isApply ? "scheduleSaved" : "on", for: result.duration)
        case .deferredUntil(let deadline):
            button.actionState = .idle
            guard deadline > Date().timeIntervalSince1970 else { return }
            let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute],
                from: Date(timeIntervalSince1970: deadline))
            showFeedback("startDeferredUntil", value: L10n.clock((time.hour ?? 0) * 60 + (time.minute ?? 0)),
                         deadline: deadline)
        case .canceled:
            button.actionState = .idle
        case .permissionRequired, .accessCheckFailed:
            let key = result.outcome == .permissionRequired ? "accessRequiredToApply" : "permissionCheckFailed"
            button.showResult(.failure, accessibility: key, for: result.duration)
            showFeedback(key)
        case .failed:
            button.showResult(.failure, accessibility: result.isApply ? "failed" : "startFailed", for: result.duration)
        }
    }

    func finishScheduleAction(_ result: ScheduleOutcome, applyingSchedule: Bool,
                              dismissAfter duration: TimeInterval = DashboardController.resultLifetime) {
        saving = false
        launching = false
        if result == .permissionRequired || result == .accessCheckFailed {
            accessReady = false
            waitingForPermission = false
        }
        showFeedback(nil)
        let button = applyingSchedule ? save : startNowButton
        let canPresent = canShowScheduleResult(window)
        if result == .canceled || !canPresent { button.actionState = .idle }
        // Starting a live block already changes the screen. Avoid replaying a
        // stale success badge if the dashboard next returns hours later.
        pendingScheduleResult = result != .canceled && (result != .saved || applyingSchedule || canPresent)
            ? (result, applyingSchedule, duration) : nil
        updateActionAvailability()
        refreshStatus()
    }

    static func runScheduleCommand(_ arguments: String, completion: @escaping (ScheduleOutcome) -> Void) {
        let command = Self.shellQuote(installedPython) + " -I " + Self.shellQuote(installPath + "/manage.py") + " " + arguments
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"" + escaped + "\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process(); let output = Pipe(); let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]; process.standardOutput = output; process.standardError = errors
            var result = ScheduleOutcome.failed
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let error = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                result = scheduleOutcome(status: process.terminationStatus, output: data, error: error)
            } catch { }
            let completed = result
            DispatchQueue.main.async { completion(completed) }
        }
    }

    static func scheduleOutcome(status: Int32, output: Data, error: Data) -> ScheduleOutcome {
        if status == 0, let response = try? JSONDecoder().decode(ScheduleResponse.self, from: output) {
            if response.ok { return .saved }
            if let deadline = response.deferredUntil, deadline.isFinite, deadline > 0 { return .deferredUntil(deadline) }
        }
        let message = String(decoding: error, as: UTF8.self)
        if message.contains("(-128)") { return .canceled }
        if message.contains("permission_required:") { return .permissionRequired }
        return .failed
    }
}

final class LifecycleSettingsViewController: NSViewController {
    typealias SetAutoStart = (Bool, @escaping (DashboardController.ScheduleOutcome) -> Void) -> Void
    private let width: CGFloat = 390
    private let inset: CGFloat = 20
    private let readAutoStart: () -> Bool?
    private let setAutoStart: SetAutoStart
    private var updatingAutoStart = false
    private let login = NSButton()
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private let quitMode = NSPopUpButton()
    private let quitDetails = NSTextField(wrappingLabelWithString: "")
    private let stack = NSStackView()

    init(readAutoStart: @escaping () -> Bool?, setAutoStart: @escaping SetAutoStart) {
        self.readAutoStart = readAutoStart
        self.setAutoStart = setAutoStart
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let surface = SurfaceView(inset: inset)
        login.setButtonType(.switch)
        login.title = L10n.text("openAtLogin")
        login.identifier = NSUserInterfaceItemIdentifier("l10n.openAtLogin")
        login.target = self
        login.action = #selector(changeAutoStart)
        feedback.font = .systemFont(ofSize: 12)
        feedback.stringValue = L10n.text("openAtLoginFailed")
        feedback.textColor = NightActionButton.failureColor
        feedback.identifier = NSUserInterfaceItemIdentifier("l10n.openAtLoginFailed")
        let quitTitle = NSTextField(labelWithString: L10n.text("quitBehavior"))
        quitTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        quitMode.addItems(withTitles: [L10n.text("quitKeepService"), L10n.text("quitStopService")])
        quitMode.identifier = NSUserInterfaceItemIdentifier("l10n.quitBehavior")
        quitMode.selectItem(at: AppPreferences.keepServiceOnQuit ? 0 : 1)
        quitMode.target = self
        quitMode.action = #selector(changeQuitMode)
        quitDetails.textColor = .secondaryLabelColor
        quitDetails.font = .systemFont(ofSize: 12)
        for control in [login, feedback, quitTitle, quitMode, quitDetails] as [NSView] {
            stack.addArrangedSubview(control)
        }
        stack.orientation = .vertical
        stack.alignment = AppPreferences.isRTL ? .trailing : .leading
        stack.detachesHiddenViews = true
        stack.spacing = 10
        stack.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight
        surface.wrap(stack)
        NSLayoutConstraint.activate([
            surface.widthAnchor.constraint(equalToConstant: width),
            feedback.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            quitMode.widthAnchor.constraint(equalTo: stack.widthAnchor),
            quitDetails.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        feedback.preferredMaxLayoutWidth = width - 2 * inset
        quitDetails.preferredMaxLayoutWidth = width - 2 * inset
        view = surface
        refreshAutoStart()
        updateQuitDetails()
        updateWindowSize()
    }

    func refreshAutoStart(failed: Bool = false) {
        guard isViewLoaded, !updatingAutoStart else { return }
        let enabled = readAutoStart()
        login.isEnabled = enabled != nil
        login.state = enabled == true ? .on : .off
        feedback.isHidden = !failed
        updateWindowSize()
    }

    func updateWindowSize() {
        let size = NSSize(width: width, height: stack.fittingSize.height + 2 * inset)
        preferredContentSize = size
        guard let window = view.window, view.bounds.size != size else { return }
        let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        let frame = NSRect(x: window.frame.minX, y: window.frame.maxY - frameSize.height,
                           width: frameSize.width, height: frameSize.height)
        window.setFrame(frame, display: window.isVisible)
    }

    @objc private func changeAutoStart() {
        guard !updatingAutoStart, login.isEnabled else { return }
        updatingAutoStart = true
        login.isEnabled = false
        feedback.isHidden = true
        updateWindowSize()
        setAutoStart(login.state == .on) { [weak self] result in
            guard let self else { return }
            self.updatingAutoStart = false
            self.refreshAutoStart(failed: result != .saved && result != .canceled)
        }
    }

    @objc private func changeQuitMode() {
        AppPreferences.keepServiceOnQuit = quitMode.indexOfSelectedItem == 0
        updateQuitDetails()
        updateWindowSize()
    }

    private func updateQuitDetails() {
        quitDetails.stringValue = L10n.text(quitMode.indexOfSelectedItem == 0 ? "quitKeepDescription" : "quitStopDescription")
    }
}
