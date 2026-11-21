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
    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 263, height: 263) }
    var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }
    var radius: CGFloat { min(bounds.width, bounds.height)/2 - 24 }
    func point(_ minute: Int) -> NSPoint {
        let angle = Double(minute)/1440 * 2 * Double.pi
        return NSPoint(x: center.x + sin(angle)*radius, y: center.y + cos(angle)*radius)
    }
    func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat { hypot(a.x-b.x, a.y-b.y) }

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
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
        circle.lineWidth = 18; NSColor.quaternaryLabelColor.setStroke(); circle.stroke()
        let arc = NSBezierPath(); arc.lineWidth = 18; arc.lineCapStyle = .round
        let a = 90-CGFloat(start)/1440*360
        arc.appendArc(withCenter: center, radius: radius, startAngle: a,
            endAngle: a-CGFloat(CircularTime.wrap(end-start))/1440*360, clockwise: true)
        ShieldDesign.accent.setStroke(); arc.stroke()
        let ticks = NSBezierPath()
        ticks.lineWidth = 1
        for minute in stride(from: 0, to: 1440, by: 30) where !minute.isMultiple(of: 360) {
            let angle = Double(minute) / 1440 * 2 * .pi
            let inner = radius + 13
            let outer = inner + (minute.isMultiple(of: 60) ? 6 : 3)
            ticks.move(to: NSPoint(x: center.x + sin(angle) * inner, y: center.y + cos(angle) * inner))
            ticks.line(to: NSPoint(x: center.x + sin(angle) * outer, y: center.y + cos(angle) * outer))
        }
        NSColor.tertiaryLabelColor.setStroke(); ticks.stroke()
        for hour in [0, 6, 12, 18] {
            let p = point(hour*60)
            let scale = (radius+18)/radius
            let text = String(format: "%02d", hour) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: center.x+(p.x-center.x)*scale-size.width/2,
                                  y: center.y+(p.y-center.y)*scale-size.height/2), withAttributes: attributes)
        }
        let marks: [(Int, String, CircularTime.Handle)] = [(start, "moon.fill", .start), (end, "sun.max.fill", .end)]
        for (minute, symbol, handle) in marks {
            let p = point(minute)
            if hoveredHandle == handle || tracking == handle {
                ShieldDesign.accent.withAlphaComponent(0.20).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x-18, y: p.y-18, width: 36, height: 36)).fill()
            }
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x-15, y: p.y-15, width: 30, height: 30)).fill()
            NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [ShieldDesign.accent]))?
                .draw(in: NSRect(x: p.x-8, y: p.y-8, width: 16, height: 16))
        }
        let duration = CircularTime.wrap(end-start)
        let value = L10n.clock(duration) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let textSize = value.size(withAttributes: attributes)
        value.draw(at: NSPoint(x: center.x-textSize.width/2, y: center.y-9), withAttributes: attributes)
        let caption = L10n.text("duration") as NSString
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let size = caption.size(withAttributes: small)
        caption.draw(at: NSPoint(x: center.x-size.width/2, y: center.y+22), withAttributes: small)
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let focus = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)); focus.lineWidth = 2; focus.stroke()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard allowsEditing else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard abs(distance(location, center)-radius) <= 24 else { return }
        window?.makeFirstResponder(self)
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
