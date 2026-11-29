import AppKit
import ApplicationServices
import CoreGraphics

/// Suppresses keyboard events only while the authenticated user's shield is active.
/// Never records keys; digits are delivered directly to our own UI, not other apps.
final class KeyboardGate {
    var tap: CFMachPort?
    var source: CFRunLoopSource?
    var digit: ((String) -> Void)?
    var erase: (() -> Void)?
    var paste: (() -> Void)?
    var failed: (() -> Void)?
    var pointerAllowed: ((CGPoint) -> Bool)?
    var trackingClick = false

    var enabled: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    static let digitCodes: [Int64: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9"
    ]
    private static let vKeyCode: Int64 = 9

    static func mask() -> CGEventMask {
        (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue) | (1 << 14)
            | [CGEventType.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
               .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
                .reduce(0) { $0 | (1 << $1.rawValue) }
    }

    func handleKeyDown(code: Int64, flags: CGEventFlags, isRepeat: Bool = false) {
        let modifiers = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn])
        if code == Self.vKeyCode && modifiers == .maskControl {
            if !isRepeat { paste?() }
            return
        }
        guard flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty else { return }
        if let value = Self.digitCodes[code] { digit?(value) }
        else if code == 51 { erase?() }
    }

    func allowsPointer(_ type: CGEventType, at point: CGPoint) -> Bool {
        switch type {
        case .leftMouseDown:
            trackingClick = pointerAllowed?(point) == true
            return trackingClick
        case .leftMouseDragged: return trackingClick
        case .leftMouseUp:
            let allowed = trackingClick; trackingClick = false; return allowed
        default: return false
        }
    }

    static func probe() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask(), callback: { _, _, event, _ in
                Unmanaged.passUnretained(event)
            }, userInfo: nil)
        guard let created = created else { return false }
        CFMachPortInvalidate(created)
        return true
    }

    func start() -> Bool {
        if enabled { return true }
        stop()
        guard AXIsProcessTrusted() else { return false }
        let reference = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: Self.mask(), callback: { _, type, event, context in
                guard let context = context else { return Unmanaged.passUnretained(event) }
                let gate = Unmanaged<KeyboardGate>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    gate.failed?()
                    return Unmanaged.passUnretained(event)
                }
                if [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                    .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel].contains(type) {
                    return gate.allowsPointer(type, at: event.location) ? Unmanaged.passUnretained(event) : nil
                }
                if type == .keyDown {
                    gate.handleKeyDown(code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
                                       isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                }
                return nil
            }, userInfo: reference)
        guard let tap = tap else { return false }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        guard let source = source else { stop(); return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return enabled
    }

    func stop() {
        if let tap = tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        tap = nil
        trackingClick = false
    }

    deinit { stop() }
}
