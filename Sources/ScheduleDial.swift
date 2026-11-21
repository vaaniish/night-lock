import AppKit

final class ScheduleDial: NSView {
    var start = 1380
    var end = 480
    var changed: ((Int, Int) -> Void)?
    var allowsEditing = true { didSet { needsDisplay = true } }
    var selected: CircularTime.Handle = .start
    var tracking: CircularTime.Handle?
    var initial = (1380, 480)
    var previousMinute = 0
    var totalShift = 0
    private var hoverArea: NSTrackingArea?
    private var hoveredHandle: CircularTime.Handle?
    private var showsKeyboardFocus = false

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 263, height: 263) }
    var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }
    var radius: CGFloat { min(bounds.width, bounds.height)/2 - 24 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingType = .none
    }

    func point(_ minute: Int) -> NSPoint { point(minute, at: radius) }

    private func point(_ minute: Int, at distance: CGFloat) -> NSPoint {
        let angle = CGFloat(minute) / 1440 * 2 * .pi
        return NSPoint(x: center.x + sin(angle) * distance, y: center.y + cos(angle) * distance)
    }

    func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat { hypot(a.x-b.x, a.y-b.y) }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        showsKeyboardFocus = true
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        showsKeyboardFocus = false
        needsDisplay = true
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
            .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let from = distance(location, point(start))
        let until = distance(location, point(end))
        let nearest: CircularTime.Handle? = min(from, until) > 24 ? nil : (from <= until ? .start : .end)
        if hoveredHandle != nearest { hoveredHandle = nearest; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hoveredHandle = nil; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let accent = ShieldDesign.accent
        let ringBounds = bounds.insetBy(dx: bounds.width / 2 - radius, dy: bounds.height / 2 - radius)
        let circle = NSBezierPath(ovalIn: ringBounds)
        circle.lineWidth = 10
        NSColor.quaternaryLabelColor.setStroke()
        circle.stroke()

        let arc = NSBezierPath()
        arc.lineWidth = circle.lineWidth
        arc.lineCapStyle = .round
        let startAngle = 90 - CGFloat(start) / 1440 * 360
        let sweep = CGFloat(CircularTime.wrap(end - start)) / 1440 * 360
        arc.appendArc(withCenter: center, radius: radius, startAngle: startAngle,
                      endAngle: startAngle - sweep, clockwise: true)
        accent.setStroke()
        arc.stroke()

        let ticks = NSBezierPath()
        ticks.lineWidth = 1
        for minute in stride(from: 0, to: 1440, by: 30) {
            let inner = radius + 15
            let outer = radius + (minute.isMultiple(of: 120) ? 21 : 17)
            ticks.move(to: point(minute, at: inner))
            ticks.line(to: point(minute, at: outer))
        }
        NSColor.tertiaryLabelColor.setStroke()
        ticks.stroke()

        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        for hour in stride(from: 0, to: 24, by: 2) {
            let position = point(hour * 60, at: radius - 24)
            let text = String(format: "%02d", hour) as NSString
            let color = hour.isMultiple(of: 6) ? NSColor.labelColor : NSColor.secondaryLabelColor
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: position.x - size.width / 2, y: position.y - size.height / 2),
                      withAttributes: attributes)
        }

        drawSymbol("moon.fill", at: point(0, at: radius - 45), size: 13, color: accent)
        drawSymbol("sun.max.fill", at: point(720, at: radius - 45), size: 13, color: .labelColor)
        drawHandle(.start, at: point(start), accent: accent)
        drawHandle(.end, at: point(end), accent: accent)
    }

    private func drawHandle(_ handle: CircularTime.Handle, at position: NSPoint, accent: NSColor) {
        let rect = NSRect(x: position.x - 12, y: position.y - 12, width: 24, height: 24)
        let marker = NSBezierPath(ovalIn: rect)
        let isStart = handle == .start
        let isActive = allowsEditing && (hoveredHandle == handle || tracking == handle)
        let isFocused = allowsEditing && showsKeyboardFocus && selected == handle && window?.firstResponder === self
        let dark = NSColor(srgbRed: 0.05, green: 0.095, blue: 0.082, alpha: 1)
        let fill = isStart || isActive ? accent : dark
        fill.setFill()
        marker.fill()
        accent.setStroke()
        marker.lineWidth = 1.5
        marker.stroke()
        drawSymbol(isStart ? "lock.fill" : "lock.open.fill", at: position, size: 11,
                   color: isStart || isActive ? dark : accent)

        if isFocused {
            let outline = NSBezierPath(ovalIn: rect.insetBy(dx: -3, dy: -3))
            outline.lineWidth = 1.5
            NSColor.labelColor.setStroke()
            outline.stroke()
        }
    }

    private func drawSymbol(_ name: String, at position: NSPoint, size: CGFloat, color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        image.draw(at: NSPoint(x: position.x - image.size.width / 2, y: position.y - image.size.height / 2),
                   from: .zero, operation: .sourceOver, fraction: 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard allowsEditing else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard abs(distance(location, center)-radius) <= 24 else { return }
        window?.makeFirstResponder(self)
        showsKeyboardFocus = false
        needsDisplay = true
        if distance(location, point(start)) <= 24 { tracking = .start; selected = .start }
        else if distance(location, point(end)) <= 24 { tracking = .end; selected = .end }
        else {
            let at = CircularTime.minute(at: location, center: center)
            if CircularTime.wrap(at-start) <= CircularTime.wrap(end-start) { tracking = .range }
            else { tracking = abs(CircularTime.delta(from: start, to: at)) < abs(CircularTime.delta(from: end, to: at)) ? .start : .end }
        }
        initial = (start, end); totalShift = 0
        previousMinute = CircularTime.minute(at: location, center: center, step: event.modifierFlags.contains(.option) ? 1 : 5)
        if tracking != .range { apply(event) }
    }
    override func mouseDragged(with event: NSEvent) { apply(event) }
    override func mouseUp(with event: NSEvent) { apply(event); tracking = nil; mouseMoved(with: event) }
    func apply(_ event: NSEvent) {
        guard allowsEditing, let handle = tracking else { return }
        let at = CircularTime.minute(at: convert(event.locationInWindow, from: nil), center: center,
                                     step: event.modifierFlags.contains(.option) ? 1 : 5)
        totalShift += CircularTime.delta(from: previousMinute, to: at); previousMinute = at
        let value = CircularTime.moved(start: initial.0, end: initial.1, handle: handle, minute: at, shift: totalShift)
        start = value.0; end = value.1; publish()
    }
    override func keyDown(with event: NSEvent) {
        guard allowsEditing else { return }
        showsKeyboardFocus = true
        let step = event.modifierFlags.contains(.option) ? 1 : 5
        switch event.keyCode {
        case 123, 125: adjust(-step)
        case 124, 126: adjust(step)
        case 49: selected = selected == .start ? .end : .start; needsDisplay = true
        default: super.keyDown(with: event)
        }
    }
    func adjust(_ amount: Int) {
        guard allowsEditing else { return }
        if selected == .start { start = CircularTime.wrap(start+amount) } else { end = CircularTime.wrap(end+amount) }
        publish()
    }
    func publish() {
        setAccessibilityLabel(L10n.text("schedule"))
        setAccessibilityValue(L10n.clock(start)+"–"+L10n.clock(end))
        changed?(start,end); needsDisplay = true
    }
}
