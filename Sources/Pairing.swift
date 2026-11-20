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

    static func openAfterTest() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--configure-authenticator"]
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: installPath + "/NightLock.app"),
            configuration: configuration)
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

final class QRWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let confirm: Bool
    var window: NSWindow?
    let field = NSSecureTextField(string: "")
    let confirmation = NSButton()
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
        guard uri.hasPrefix("otpauth://totp/"), uri.utf8.count < 1024,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { throw LocalError.configuration }
        filter.setValue(Data(uri.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { throw LocalError.configuration }
        let quietZone = image.extent.insetBy(dx: -4, dy: -4)
        let padded = image.composited(over: CIImage(color: .white).cropped(to: quietZone))
        let scaled = padded.transformed(by: CGAffineTransform(scaleX: 7, y: 7))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else {
            throw LocalError.configuration
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: confirm ? 565 : 510),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = L10n.text("qrTitle")
        let text = NSTextField(wrappingLabelWithString: L10n.text(confirm ? "pairGuiInstructions" : "qrText"))
        text.alignment = .center
        let view = NSImageView(image: NSImage(cgImage: cg, size: NSSize(width: 340, height: 340)))
        view.imageScaling = .scaleProportionallyUpOrDown
        let close = NSButton(title: L10n.text(confirm ? "cancel" : "qrClose"), target: self, action: #selector(close))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\u{1b}"
        var rows: [NSView] = [text, view]
        if confirm {
            field.placeholderString = L10n.text("pairConfirmCode")
            field.setAccessibilityLabel(L10n.text("pairConfirmCode"))
            field.alignment = .center
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: 300).isActive = true
            confirmation.title = L10n.text("pairConfirm")
            confirmation.target = self
            confirmation.action = #selector(submit)
            confirmation.bezelStyle = .rounded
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
            text.widthAnchor.constraint(equalToConstant: 424),
            view.widthAnchor.constraint(equalToConstant: 320), view.heightAnchor.constraint(equalToConstant: 320)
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
