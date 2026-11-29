import AppKit
import CoreImage
import Foundation
import Security

enum PairingSetup {
    enum Operation {
        case enroll, connect, remove

        var failureKey: String { self == .remove ? "pairRemoveFailed" : "pairFailed" }
    }

    static func resultKey(status: Int32, output: String, error: String, operation: Operation = .enroll) -> String {
        if status == 0 {
            let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if operation == .remove, result == "pair_removed" { return "pairRemoved" }
            if operation != .remove, result == "pair_success" { return "pairDone" }
        }
        if error.contains("(-128)") || error.contains("pair_cancelled") { return "pairCancelled" }
        if error.contains("pair_already_configured") { return "pairAlready" }
        if error.contains("pair_active") { return operation == .enroll ? "pairActive" : "pairManageActive" }
        if error.contains("pair_invalid_code") { return operation == .remove ? "pairRemoveInvalid" : "pairInvalid" }
        if operation == .remove, error.contains("pair_rate_limited") { return "pairRemoveRateLimited" }
        if error.contains("pair_busy") { return "pairBusy" }
        if operation == .remove, error.contains("pair_not_configured") { return "pairNotConfigured" }
        return operation.failureKey
    }

    static func run(completion: @escaping (String) -> Void) {
        let language = AppPreferences.languages.first { $0.0 == AppPreferences.language }?.0 ?? "ru"
        let script = "do shell script \"'\(installedPython)' -I '\(installPath)/manage.py' pair --gui --language \(language)\" with administrator privileges"
        runAuthorized(operation: .enroll, completion: completion) { try commandResult(arguments: ["-e", script]) }
    }

    static func runInline(secret: String, code: String, completion: @escaping (String) -> Void) {
        runRequest("pair-inline", operation: .connect, fields: ["secret": secret, "code": code], completion: completion)
    }

    static func runRemoval(code: String, completion: @escaping (String) -> Void) {
        runRequest("unpair", operation: .remove, fields: ["code": code], completion: completion)
    }

    private static func runRequest(_ command: String, operation: Operation, fields: [String: String],
                                   completion: @escaping (String) -> Void) {
        let script = """
        on run argv
            do shell script ("'\(installedPython)' -I '\(installPath)/manage.py' \(command) --request-file " & quoted form of (item 1 of argv)) with administrator privileges
        end run
        """
        runAuthorized(operation: operation, completion: completion) {
            let template = FileManager.default.temporaryDirectory.appendingPathComponent("NightLock-pairing.XXXXXXXX")
            var path = template.path.utf8CString
            let directory = try path.withUnsafeMutableBufferPointer { buffer -> URL in
                guard let directory = mkdtemp(buffer.baseAddress!) else { throw LocalError.configuration }
                return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
            }
            defer { try? FileManager.default.removeItem(at: directory) }
            guard chmod(directory.path, 0o700) == 0 else { throw LocalError.configuration }
            let request = directory.appendingPathComponent("request.json")
            let payload = try JSONSerialization.data(withJSONObject: fields)
            try writeRequest(payload, to: request)
            return try commandResult(arguments: ["-e", script, request.path])
        }
    }

    private static func writeRequest(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LocalError.configuration }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fchmod(descriptor, 0o600) == 0 else { throw LocalError.configuration }
        try handle.write(contentsOf: data)
    }

    private static func runAuthorized(operation: Operation, completion: @escaping (String) -> Void,
                                      command: @escaping () throws -> (status: Int32, output: String, error: String)) {
        DispatchQueue.global(qos: .userInitiated).async {
            let key: String
            if let result = try? command() {
                key = resultKey(status: result.status, output: result.output, error: result.error, operation: operation)
            } else {
                key = operation.failureKey
            }
            DispatchQueue.main.async { completion(key) }
        }
    }

    private static func commandResult(arguments: [String]) throws -> (status: Int32, output: String, error: String) {
        let task = Process()
        let output = Pipe(), error = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = arguments
        task.standardOutput = output
        task.standardError = error
        try task.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        let problem = error.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: result, as: UTF8.self), String(decoding: problem, as: UTF8.self))
    }
}

final class PairingShortcut: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        PairingSetup.run { key in
            if key != "pairCancelled" {
                let alert = NSAlert()
                alert.messageText = L10n.text("qrTitle")
                alert.informativeText = L10n.text(key)
                alert.runModal()
            }
            NSApp.terminate(nil)
        }
    }
}

private enum PairingPresentation {
    static let surface = NSColor(srgbRed: 0.078, green: 0.090, blue: 0.103, alpha: 1)
    static let outline = NSColor.white.withAlphaComponent(0.14)

    static func label(_ key: String, size: CGFloat = 14, weight: NSFont.Weight = .regular,
                      secondary: Bool = false, selectable: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: L10n.text(key))
        label.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.alignment = .center
        label.isSelectable = selectable
        return label
    }

    static func qrView(uri: String, maxSide: CGFloat) throws -> NSView {
        guard uri.hasPrefix("otpauth://totp/"), uri.utf8.count < 1024,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { throw LocalError.configuration }
        filter.setValue(Data(uri.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage else { throw LocalError.configuration }
        let quietZone = code.extent.insetBy(dx: -4, dy: -4)
        let padded = code.composited(over: CIImage(color: .white).cropped(to: quietZone))
        let modules = quietZone.width
        let scale = max(1, floor(maxSide / modules))
        let scaled = padded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else {
            throw LocalError.configuration
        }
        return PairingQRCodeView(image: image)
    }
}

private final class PairingQRCodeView: NSView {
    let image: NSImage

    init(image: CGImage) {
        self.image = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width), height: CGFloat(image.height)))
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.text("shieldQR"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { image.size }

    override func draw(_ dirtyRect: NSRect) {
        let context = NSGraphicsContext.current
        context?.saveGraphicsState()
        context?.imageInterpolation = .none
        image.draw(in: bounds)
        context?.restoreGraphicsState()
    }
}

final class DashboardPairingOverlay: NSView {
    typealias SubmitCode = (String, String, @escaping (String) -> Void) -> Void
    typealias VerifyCode = (String, @escaping (String) -> Void) -> Void
    let codeDisplay = ShieldCodeDisplay(label: L10n.text("pairCode6"))
    let isRemoval: Bool
    var isOperationAvailable = true {
        didSet { updateConfirmationAvailability() }
    }
    var shouldSubmit: () -> Bool = { true }
    private let closeButton = NightActionButton()
    private let confirmation = NightActionButton()
    private let status = PairingPresentation.label("confirmFromAuthenticator", size: 12, secondary: true)
    private var verifyCode: VerifyCode?
    private var completion: ((String?) -> Void)?
    private(set) var isSubmitting = false

    convenience init(frame: NSRect, submitCode: @escaping SubmitCode, completion: @escaping (String?) -> Void) throws {
        let secret = try Self.generateSecret()
        let accountSuffix = UUID().uuidString.prefix(6)
        let uri = "otpauth://totp/NightLock%3AMacBook-\(accountSuffix)?secret=\(secret)&issuer=NightLock&algorithm=SHA1&digits=6&period=30"
        let qr = try PairingPresentation.qrView(uri: uri, maxSide: 276)
        self.init(frame: frame, qr: qr, verifyCode: { code, report in submitCode(secret, code, report) }, completion: completion)
    }

    convenience init(frame: NSRect, removeWithCode: @escaping VerifyCode, completion: @escaping (String?) -> Void) {
        self.init(frame: frame, qr: nil, verifyCode: removeWithCode, completion: completion)
    }

    private init(frame: NSRect, qr: NSView?, verifyCode: @escaping VerifyCode, completion: @escaping (String?) -> Void) {
        self.verifyCode = verifyCode
        self.completion = completion
        isRemoval = qr == nil
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor

        let card = SurfaceView()
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        let title = PairingPresentation.label(isRemoval ? "pairRemoveConfirmTitle" : "qrTitle", size: 20, weight: .semibold)
        let instructions = PairingPresentation.label(isRemoval ? "pairRemoveConfirmText" : "pairManageScan",
                                                     secondary: true, selectable: !isRemoval)
        codeDisplay.identifier = NSUserInterfaceItemIdentifier("l10n.pairCode6")
        codeDisplay.allowsKeyboardEntry = true
        codeDisplay.onDigitsChanged = { [weak self] _ in
            self?.resetStatus()
            self?.updateConfirmationAvailability()
        }

        closeButton.title = L10n.text("qrClose")
        closeButton.identifier = NSUserInterfaceItemIdentifier("l10n.qrClose")
        closeButton.target = self
        closeButton.action = #selector(dismiss)
        closeButton.isBordered = false
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.keyEquivalentModifierMask = []

        let confirmationKey = isRemoval ? "pairRemove" : "pairManageConnect"
        confirmation.title = L10n.text(confirmationKey)
        confirmation.identifier = NSUserInterfaceItemIdentifier("l10n.\(confirmationKey)")
        confirmation.target = self
        confirmation.action = #selector(submit)
        confirmation.isBordered = false
        confirmation.emphasized = true
        updateConfirmationAvailability()

        let actions = NSStackView(views: [closeButton, confirmation])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10
        actions.userInterfaceLayoutDirection = AppPreferences.isRTL ? .rightToLeft : .leftToRight
        codeDisplay.nextKeyView = closeButton
        closeButton.nextKeyView = confirmation
        confirmation.nextKeyView = codeDisplay

        var views: [NSView] = [title, instructions]
        if let qr { views += [qr, status, codeDisplay] }
        else { views += [codeDisplay, status] }
        views.append(actions)
        resetStatus()
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        card.wrap(stack)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 428),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -card.inset),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            instructions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focusCodeEntry() {
        if codeDisplay.allowsKeyboardEntry { window?.makeFirstResponder(codeDisplay) }
    }

    override func accessibilityPerformCancel() -> Bool {
        guard !isSubmitting, completion != nil else { return false }
        dismiss()
        return true
    }

    @objc func dismiss() {
        guard !isSubmitting else { return }
        finish()
    }

    private var canSubmit: Bool {
        !isSubmitting && isOperationAvailable && verifyCode != nil && QRWindow.validCode(codeDisplay.digits)
    }

    private func updateConfirmationAvailability() {
        confirmation.isEnabled = canSubmit
    }

    @objc private func submit() {
        guard canSubmit, shouldSubmit(), canSubmit, let verifyCode else { return }
        let code = codeDisplay.digits
        isSubmitting = true
        codeDisplay.allowsKeyboardEntry = false
        closeButton.isEnabled = false
        updateConfirmationAvailability()
        confirmation.setActionState(.working, accessibility: "pairWorking")
        resetStatus()
        verifyCode(code) { [weak self] key in
            guard let self else { return }
            self.isSubmitting = false
            self.confirmation.actionState = .idle
            switch key {
            case "pairDone", "pairRemoved": self.finish(key)
            case "pairCancelled", "pairInvalid", "pairRemoveInvalid", "pairRemoveRateLimited", "pairBusy":
                self.codeDisplay.allowsKeyboardEntry = true
                self.closeButton.isEnabled = true
                self.focusCodeEntry()
                if key != "pairCancelled" {
                    if key == "pairInvalid" || key == "pairRemoveInvalid" { self.codeDisplay.showInvalidCode() }
                    self.showStatus(key == "pairInvalid" ? "pairTryAgain" : key, error: true)
                }
            default:
                self.verifyCode = nil
                self.codeDisplay.digits = ""
                self.showStatus(key, error: true)
                self.closeButton.isEnabled = true
            }
            self.updateConfirmationAvailability()
        }
    }

    private func resetStatus() {
        if isRemoval { status.isHidden = true }
        else { showStatus("confirmFromAuthenticator") }
    }

    private func showStatus(_ key: String, error: Bool = false) {
        status.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        status.stringValue = L10n.text(key)
        status.textColor = error ? ShieldCodeDisplay.errorColor : .secondaryLabelColor
        status.isHidden = false
    }

    private func finish(_ result: String? = nil) {
        verifyCode = nil
        codeDisplay.digits = ""
        let done = completion
        completion = nil
        done?(result)
    }

    private static func generateSecret() throws -> String {
        let byteCount = 20
        var entropy = Data(count: byteCount)
        defer { entropy.resetBytes(in: 0..<byteCount) }
        guard entropy.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, byteCount, $0.baseAddress!) })
                == errSecSuccess else { throw LocalError.configuration }

        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
        var encoded = [UInt8]()
        encoded.reserveCapacity(32)
        var pending: UInt16 = 0
        var bits = 0
        for byte in entropy {
            pending = (pending << 8) | UInt16(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                encoded.append(alphabet[Int((pending >> bits) & 31)])
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }
}

enum AuthenticatorPresentation {
    static let qrIcon = NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))

    static func status(for paired: Bool?) -> (key: String, color: NSColor) {
        switch paired {
        case true?: ("authenticatorConnectedStatus", NightActionButton.successColor)
        case false?: ("authenticatorDisconnectedStatus", NightActionButton.failureColor)
        case nil: ("authenticatorStatusUnavailable", .secondaryLabelColor)
        }
    }
}

final class AuthenticatorStatusView: NSStackView {
    private let dot = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(paired: Bool?) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        userInterfaceLayoutDirection = .leftToRight
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .regular))
        dot.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8)
        ])
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        refresh(paired: paired)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh(paired: Bool?) {
        let views: [NSView] = AppPreferences.isRTL ? [label, dot] : [dot, label]
        if arrangedSubviews.first !== views.first {
            for view in arrangedSubviews { view.removeFromSuperview() }
            for view in views { addArrangedSubview(view) }
        }
        let (key, color) = AuthenticatorPresentation.status(for: paired)
        label.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        label.stringValue = L10n.text(key)
        label.textColor = color
        dot.contentTintColor = color
    }
}

final class ShieldPairingOverlay: NSView {
    let codeDisplay = ShieldCodeDisplay(label: L10n.text("confirmFromAuthenticator"))
    let closeButton: NightActionButton
    let confirmation: NightActionButton
    let isEnrollment: Bool
    let message = PairingPresentation.label("confirmFromAuthenticator", size: 12, secondary: true)
    private let statusView: AuthenticatorStatusView
    var isSubmitting = false {
        didSet {
            closeButton.isEnabled = !isSubmitting
            confirmation.actionState = isSubmitting ? .working : .idle
            updateConfirmation()
        }
    }

    init(uri: String? = nil, available: NSSize, target: AnyObject, close: Selector, submit: Selector) throws {
        let maxQRSide = min(260, max(96, floor(available.height - 258)))
        let qr = try uri.map { try PairingPresentation.qrView(uri: $0, maxSide: maxQRSide) }
        isEnrollment = qr != nil
        statusView = AuthenticatorStatusView(paired: !isEnrollment)
        closeButton = NightActionButton(title: L10n.text("qrClose"), target: target, action: close)
        let confirmationKey = isEnrollment ? "pairManageConnect" : "shieldUnlock"
        confirmation = NightActionButton(title: L10n.text(confirmationKey), target: target, action: submit)
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor

        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = PairingPresentation.surface.cgColor
        card.layer?.cornerRadius = 18
        card.layer?.borderWidth = 1
        card.layer?.borderColor = PairingPresentation.outline.cgColor
        addSubview(card)

        let title = PairingPresentation.label(isEnrollment ? "qrTitle" : "authenticator", size: 20, weight: .semibold)
        let instructions = PairingPresentation.label(isEnrollment ? "scanAuthenticator" : "shieldManageAfterUnlock",
                                                     size: isEnrollment ? 14 : 12, secondary: true)
        codeDisplay.onRetry = { [weak self] in self?.showMessage("confirmFromAuthenticator") }
        codeDisplay.onDigitsChanged = { [weak self] _ in self?.updateConfirmation() }
        codeDisplay.identifier = NSUserInterfaceItemIdentifier("l10n.pairCode6")
        closeButton.isBordered = false
        closeButton.identifier = NSUserInterfaceItemIdentifier("l10n.qrClose")
        confirmation.isBordered = false
        confirmation.emphasized = true
        confirmation.identifier = NSUserInterfaceItemIdentifier("l10n.\(confirmationKey)")
        updateConfirmation()
        let actions = NSStackView(views: AppPreferences.isRTL ? [confirmation, closeButton] : [closeButton, confirmation])
        actions.userInterfaceLayoutDirection = .leftToRight
        actions.spacing = 10
        var rows: [NSView] = [title, statusView]
        if let qr { rows += [instructions, qr, message, codeDisplay] }
        else { rows += [message, codeDisplay, instructions] }
        let stack = NSStackView(views: rows + [actions])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = available.height <= 560 ? 8 : 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        let width = min(400, max(306, available.width - 28))
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: width),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 19),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -19),
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            title.widthAnchor.constraint(equalToConstant: width - 28),
            instructions.widthAnchor.constraint(equalTo: title.widthAnchor),
            message.widthAnchor.constraint(equalTo: title.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshStatusAppearance() { statusView.refresh(paired: !isEnrollment) }

    private func updateConfirmation() {
        confirmation.isEnabled = !isSubmitting && QRWindow.validCode(codeDisplay.digits)
    }

    func showMessage(_ key: String, value: String? = nil, error: Bool = false) {
        message.identifier = value == nil ? NSUserInterfaceItemIdentifier("l10n.\(key)") : nil
        message.stringValue = value.map { L10n.text(key, $0) } ?? L10n.text(key)
        message.textColor = error ? ShieldCodeDisplay.errorColor : .secondaryLabelColor
    }
}

final class QRWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let confirm: Bool
    var window: NSWindow?
    let field = NSSecureTextField(string: "")
    let confirmation = NightActionButton()
    let complete: (String?) -> Void

    init(confirm: Bool = false, complete: @escaping (String?) -> Void = { code in
        guard let code else { exit(3) }
        FileHandle.standardOutput.write(Data((code + "\n").utf8))
        exit(0)
    }) {
        self.confirm = confirm
        self.complete = complete
    }

    static func validCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    @objc func close() {
        if confirm { complete(nil) } else { NSApp.terminate(nil) }
    }

    func windowWillClose(_ notification: Notification) { close() }

    func controlTextDidChange(_ notification: Notification) {
        confirmation.isEnabled = Self.validCode(field.stringValue)
    }

    @objc func submit() {
        let code = field.stringValue
        guard Self.validCode(code) else { return }
        field.stringValue = ""
        complete(code)
    }

    func makeWindow(uri: String) throws -> NSWindow {
        let qr = try PairingPresentation.qrView(uri: uri, maxSide: 308)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 454, height: confirm ? 510 : 444),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = L10n.text("qrTitle")
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = PairingPresentation.surface
        window.titlebarAppearsTransparent = true
        let text = PairingPresentation.label("scanAuthenticator", secondary: true)
        let close = NightActionButton(title: L10n.text(confirm ? "cancel" : "qrClose"), target: self, action: #selector(close))
        close.isBordered = false
        close.keyEquivalent = "\u{1b}"
        var rows: [NSView] = [text, qr]
        if confirm {
            field.placeholderString = L10n.text("confirmFromAuthenticator")
            field.setAccessibilityLabel(L10n.text("confirmFromAuthenticator"))
            field.alignment = .center
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
            confirmation.title = L10n.text("pairConfirm")
            confirmation.target = self
            confirmation.action = #selector(submit)
            confirmation.isBordered = false
            confirmation.emphasized = true
            confirmation.keyEquivalent = "\r"
            confirmation.isEnabled = false
            let actions = NSStackView(views: [close, confirmation])
            actions.spacing = 10
            rows += [field, actions]
        } else {
            rows.append(close)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 19
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: window.contentView!.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor),
            text.widthAnchor.constraint(equalToConstant: 382)
        ])
        window.delegate = self
        return window
    }

    func show(uri: String) throws {
        let window = try makeWindow(uri: uri)
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        if confirm { window.makeFirstResponder(field) }
        NSApp.activate(ignoringOtherApps: true)
    }
}
