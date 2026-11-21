import AppKit
import CoreImage
import Foundation

enum PairingSetup {
    static func resultKey(status: Int32, output: String, error: String) -> String {
        if status == 0 && output.trimmingCharacters(in: .whitespacesAndNewlines) == "pair_success" {
            return "pairDone"
        }
        if error.contains("(-128)") || error.contains("pair_cancelled") { return "pairCancelled" }
        if error.contains("pair_already_configured") { return "pairAlready" }
        if error.contains("pair_active") { return "pairActive" }
        if error.contains("pair_invalid_code") { return "pairInvalid" }
        if error.contains("pair_busy") { return "pairBusy" }
        return "pairFailed"
    }

    static func run(completion: @escaping (String) -> Void) {
        let language = AppPreferences.languages.first { $0.0 == AppPreferences.language }?.0 ?? "ru"
        let script = "do shell script \"/usr/bin/python3 -I '/Library/Application Support/NightLock/manage.py' pair --gui --language \(language)\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            let output = Pipe(), error = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", script]
            task.standardOutput = output
            task.standardError = error
            var key = "pairFailed"
            do {
                try task.run()
                let result = output.fileHandleForReading.readDataToEndOfFile()
                let problem = error.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                key = resultKey(status: task.terminationStatus,
                    output: String(decoding: result, as: UTF8.self), error: String(decoding: problem, as: UTF8.self))
            } catch { }
            let completedKey = key
            DispatchQueue.main.async { completion(completedKey) }
        }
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
                      secondary: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: L10n.text(key))
        label.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.alignment = .center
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

final class ShieldPairingButton: NSButton {
    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 38) }

    func refreshAppearance() {
        toolTip = L10n.text("shieldQR")
        setAccessibilityLabel(toolTip)
        contentTintColor = ShieldDesign.accent
    }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        let color = ShieldDesign.accent
        color.withAlphaComponent(isHighlighted ? 0.26 : 0.11).setFill()
        circle.fill()
        color.withAlphaComponent(0.42).setStroke()
        circle.stroke()
        super.draw(dirtyRect)
    }
}

final class ShieldPairingOverlay: NSView {
    let codeDisplay = ShieldCodeDisplay()
    let closeButton: NightActionButton
    let message = PairingPresentation.label("confirmFromAuthenticator", size: 12, secondary: true)

    init(uri: String, available: NSSize, target: AnyObject, close: Selector) throws {
        let qr = try PairingPresentation.qrView(uri: uri, maxSide: min(275, max(128, floor(available.height - 240))))
        closeButton = NightActionButton(title: L10n.text("qrClose"), target: target, action: close)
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

        let title = PairingPresentation.label("qrTitle", size: 20, weight: .semibold)
        let instructions = PairingPresentation.label("scanAuthenticator", secondary: true)
        codeDisplay.setAccessibilityElement(true)
        codeDisplay.setAccessibilityRole(.textField)
        codeDisplay.setAccessibilityLabel(L10n.text("confirmFromAuthenticator"))
        codeDisplay.digits = ""
        closeButton.isBordered = false
        closeButton.identifier = NSUserInterfaceItemIdentifier("l10n.qrClose")
        let stack = NSStackView(views: [title, instructions, qr, message, codeDisplay, closeButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = available.height < 500 ? 8 : 12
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

    func showMessage(_ key: String, value: String? = nil) {
        message.identifier = value == nil ? NSUserInterfaceItemIdentifier("l10n.\(key)") : nil
        message.stringValue = value.map { L10n.text(key, $0) } ?? L10n.text(key)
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
