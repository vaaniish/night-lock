import AppKit

enum ShieldDesign {
    static var accent: NSColor { AppPreferences.accent.color }

    static func remaining(until deadline: Double?, now: Double) -> String {
        guard let deadline, deadline.isFinite, now.isFinite else { return "––:––:––" }
        let seconds = Int(min(ceil(max(0, deadline - now)), 359_999))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

/// Native button tracking and accessibility, with the same styling in both windows.
final class NightActionButton: NSButton {
    enum State: CaseIterable {
        case idle, working, success, failure, removed

        var accessibilityKey: String? {
            switch self {
            case .idle: return nil
            case .working: return "saving"
            case .success: return "scheduleSaved"
            case .failure: return "failed"
            case .removed: return "pairRemoved"
            }
        }
    }

    static let successColor = NSColor(srgbRed: 0.46, green: 0.88, blue: 0.64, alpha: 1)
    private static let workingColor = NSColor(srgbRed: 0.98, green: 0.79, blue: 0.38, alpha: 1)
    static let failureColor = NSColor(srgbRed: 0.98, green: 0.55, blue: 0.55, alpha: 1)
    private static let transitionDuration: TimeInterval = 0.38
    private static let spinnerPeriod: TimeInterval = 0.9

    var emphasized = false { didSet { needsDisplay = true } }
    var idleIconColor: NSColor? { didSet { needsDisplay = true } }
    var actionState: State {
        get { targetState }
        set { setActionState(newValue) }
    }
    var isWorking: Bool { actionState == .working }
    var showsSuccess: Bool { actionState == .success }

    private var targetState = State.idle
    private var restoration: DispatchWorkItem?
    private var transition: (start: TimeInterval, from: [State: CGFloat])?
    private var animationTimer: Timer?
    private var animationTime: TimeInterval = 0
    private var hoverArea: NSTrackingArea?
    private var hovered = false
    private let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let accentForeground = NSColor(srgbRed: 0.04, green: 0.12, blue: 0.09, alpha: 1)

    deinit {
        restoration?.cancel()
        animationTimer?.invalidate()
    }

    func setActionState(_ state: State, accessibility key: String? = nil) {
        restoration?.cancel()
        restoration = nil
        setAccessibilityValue((key ?? state.accessibilityKey).map { L10n.text($0) })
        guard state != targetState else { return }

        // The fade and spinner give feedback about the action, including with Reduce Motion on.
        animationTime = ProcessInfo.processInfo.systemUptime
        if window != nil {
            transition = (animationTime, stateOpacities(at: animationTime))
        } else {
            transition = nil
        }
        targetState = state
        needsDisplay = true
        updateAnimationTimer()
        if window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    func showResult(_ state: State, accessibility key: String? = nil, for duration: TimeInterval = 1.2) {
        setActionState(state, accessibility: key)
        let restore = DispatchWorkItem { [weak self] in self?.actionState = .idle }
        restoration = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: restore)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { transition = nil }
        updateAnimationTimer()
    }

    private func updateAnimationTimer() {
        guard window != nil, transition != nil || isWorking else {
            animationTimer?.invalidate()
            animationTimer = nil
            return
        }
        guard animationTimer == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            self?.animate()
        }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func animate() {
        animationTime = ProcessInfo.processInfo.systemUptime
        if let transition, animationTime - transition.start >= Self.transitionDuration {
            self.transition = nil
        }
        needsDisplay = true
        updateAnimationTimer()
    }

    private func stateOpacities(at now: TimeInterval) -> [State: CGFloat] {
        guard let transition else { return [targetState: 1] }
        let fraction = min(1, max(0, (now - transition.start) / Self.transitionDuration))
        let eased = CGFloat((1 - cos(.pi * fraction)) / 2)
        var weights = transition.from.mapValues { $0 * (1 - eased) }
        weights[targetState, default: 0] += eased
        return weights
    }

    override var image: NSImage? {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }

    override var imagePosition: NSControl.ImagePosition {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        let size = contentLayout().size
        return NSSize(width: ceil(size.width) + 32, height: max(36, ceil(size.height) + 12))
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSColor.black.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp,
                                                       .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacities = stateOpacities(at: animationTime)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        let active = isEnabled && (hovered || isHighlighted)
        let accent = ShieldDesign.accent
        let idleFill = emphasized && isEnabled ? accent.withAlphaComponent(active ? 0.88 : 1)
            : accent.withAlphaComponent(active ? 0.15 : 0.055)
        let fills: [State: NSColor] = [.idle: idleFill, .working: Self.workingColor, .success: Self.successColor,
                                      .failure: Self.failureColor, .removed: Self.failureColor]
        var fill = idleFill
        var total: CGFloat = 0
        for state in State.allCases {
            guard let opacity = opacities[state], opacity > 0, let color = fills[state] else { continue }
            total += opacity
            fill = fill.blended(withFraction: opacity / total, of: color) ?? color
        }
        fill.setFill()
        outline.fill()

        let idle = opacities[.idle, default: 0]
        if idle > 0 && (!emphasized || !isEnabled) {
            accent.withAlphaComponent((active ? 0.52 : 0.22) * idle).setStroke()
            outline.stroke()
        }
        if idle > 0 {
            drawIdleContent(opacity: idle)
        }
        for state in [State.working, .success, .failure, .removed] {
            if let opacity = opacities[state], opacity > 0 {
                drawStatus(state, opacity: opacity, time: animationTime)
            }
        }
    }

    private func contentLayout() -> (size: NSSize, titleOrigin: NSPoint, icon: NSRect) {
        let text = imagePosition == .imageOnly && image != nil ? "" : title
        let textSize = (text as NSString).size(withAttributes: [.font: titleFont])
        guard let image, imagePosition != .noImage, image.size.width > 0, image.size.height > 0 else {
            return (textSize, .zero, .zero)
        }

        let scale = min(1, 18 / max(image.size.width, image.size.height))
        let iconSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let spacing: CGFloat = text.isEmpty ? 0 : 6
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        switch imagePosition {
        case .imageLeft, .imageRight, .imageLeading, .imageTrailing:
            let iconOnLeft = imagePosition == .imageLeft || imagePosition == (rtl ? .imageTrailing : .imageLeading)
            let height = max(textSize.height, iconSize.height)
            let title = NSPoint(x: iconOnLeft ? iconSize.width + spacing : 0, y: (height - textSize.height) / 2)
            let icon = NSRect(x: iconOnLeft ? 0 : textSize.width + spacing, y: (height - iconSize.height) / 2,
                              width: iconSize.width, height: iconSize.height)
            return (NSSize(width: textSize.width + iconSize.width + spacing, height: height), title, icon)
        case .imageAbove, .imageBelow:
            let iconFirst = (imagePosition == .imageAbove) == isFlipped
            let width = max(textSize.width, iconSize.width)
            let title = NSPoint(x: (width - textSize.width) / 2, y: iconFirst ? iconSize.height + spacing : 0)
            let icon = NSRect(x: (width - iconSize.width) / 2, y: iconFirst ? 0 : textSize.height + spacing,
                              width: iconSize.width, height: iconSize.height)
            return (NSSize(width: width, height: textSize.height + iconSize.height + spacing), title, icon)
        default:
            let size = NSSize(width: max(textSize.width, iconSize.width), height: max(textSize.height, iconSize.height))
            let title = NSPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2)
            let icon = NSRect(x: (size.width - iconSize.width) / 2, y: (size.height - iconSize.height) / 2,
                              width: iconSize.width, height: iconSize.height)
            return (size, title, icon)
        }
    }

    private func drawIdleContent(opacity: CGFloat) {
        let foreground = emphasized && isEnabled
            ? accentForeground
            : (isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor)
        let layout = contentLayout()
        let x = bounds.midX - layout.size.width / 2
        let y = bounds.midY - layout.size.height / 2
        if let image, !layout.icon.isEmpty {
            let tint = idleIconColor ?? (image.isTemplate ? foreground : nil)
            let drawable = tint.map { color in
                NSImage(size: image.size, flipped: false) { rect in
                    image.draw(in: rect)
                    color.setFill()
                    rect.fill(using: .sourceIn)
                    return true
                }
            } ?? image
            drawable.draw(in: layout.icon.offsetBy(dx: x, dy: y), from: .zero, operation: .sourceOver,
                          fraction: opacity, respectFlipped: true, hints: nil)
        }
        if imagePosition != .imageOnly || image == nil {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: titleFont, .foregroundColor: foreground.withAlphaComponent(foreground.alphaComponent * opacity)
            ]
            (title as NSString).draw(at: NSPoint(x: x + layout.titleOrigin.x, y: y + layout.titleOrigin.y),
                                     withAttributes: attributes)
        }
    }

    private func drawStatus(_ state: State, opacity: CGFloat, time: TimeInterval) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let up: CGFloat = isFlipped ? -1 : 1
        let symbol = NSBezierPath()
        switch state {
        case .idle:
            return
        case .working:
            let angle = 360 * CGFloat(time.truncatingRemainder(dividingBy: Self.spinnerPeriod) / Self.spinnerPeriod)
            symbol.appendArc(withCenter: center, radius: 6, startAngle: -angle * up, endAngle: -angle * up + 250)
        case .success:
            symbol.move(to: NSPoint(x: center.x - 7, y: center.y))
            symbol.line(to: NSPoint(x: center.x - 2, y: center.y - 5 * up))
            symbol.line(to: NSPoint(x: center.x + 7, y: center.y + 5 * up))
        case .failure:
            symbol.move(to: NSPoint(x: center.x - 5, y: center.y - 5))
            symbol.line(to: NSPoint(x: center.x + 5, y: center.y + 5))
            symbol.move(to: NSPoint(x: center.x - 5, y: center.y + 5))
            symbol.line(to: NSPoint(x: center.x + 5, y: center.y - 5))
        case .removed:
            symbol.move(to: NSPoint(x: center.x - 6, y: center.y))
            symbol.line(to: NSPoint(x: center.x + 6, y: center.y))
        }
        symbol.lineWidth = 2.5
        symbol.lineCapStyle = .round
        symbol.lineJoinStyle = .round
        accentForeground.withAlphaComponent(opacity).setStroke()
        symbol.stroke()
    }
}

final class ShieldBackdrop: NSView {
    let art = ASCIIArtView()
    var protectedContent: NSView?
    var protectedControls: [NSView] = []
    var onPlanetFrame: (([ASCIIPlanetaryMotion.Placement]) -> Void)?
    var focusedPlanet: ASCIIPlanetaryMotion.Planet? {
        get { art.solarFocus }
        set { art.solarFocus = newValue }
    }
    var animation: ShieldAnimation {
        get { art.animation }
        set {
            art.animation = newValue
            needsDisplay = true
        }
    }

    var planetPlacements: [ASCIIPlanetaryMotion.Placement] {
        guard animation == .earth, !bounds.isEmpty else { return [] }
        if let subject = art.camera.planet,
           let placement = ASCIIPlanetaryMotion.cameraPlacement(for: subject, elapsed: art.elapsed,
                    progress: art.camera.progress, in: bounds) {
            return [placement]
        }
        return ASCIIPlanetaryMotion.planetPlacements(art.elapsed, in: bounds)
    }

    func publishPlanetFrame() {
        onPlanetFrame?(planetPlacements)
    }

    override func layout() {
        super.layout()
        publishPlanetFrame()
    }

    var quietArtRect: CGRect {
        guard let protectedContent else { return .zero }
        let content = art.convert(protectedContent.bounds, from: protectedContent)
        guard !content.isEmpty else { return .zero }
        let middle = NSPoint(x: art.bounds.midX, y: art.bounds.midY)
        let width = max(middle.x - content.minX, content.maxX - middle.x)
        let height = max(middle.y - content.minY, content.maxY - middle.y)
        return CGRect(x: middle.x - width, y: middle.y - height, width: 2 * width, height: 2 * height)
    }

    var protectedArtRects: [CGRect] {
        protectedControls.filter { !$0.isHiddenOrHasHiddenAncestor }.map { art.convert($0.bounds, from: $0) }
    }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        art.frame = bounds
        art.autoresizingMask = [.width, .height]
        addSubview(art)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let accent = ShieldDesign.accent
        let edgeBase = animation == .earth ? NSColor(srgbRed: 0.042, green: 0.052, blue: 0.062, alpha: 1)
            : NSColor(srgbRed: 0.052, green: 0.052, blue: 0.052, alpha: 1)
        let centerBase = animation == .earth ? NSColor(srgbRed: 0.073, green: 0.086, blue: 0.099, alpha: 1)
            : NSColor(srgbRed: 0.086, green: 0.086, blue: 0.086, alpha: 1)
        let edge = edgeBase.blended(withFraction: 0.022, of: accent) ?? edgeBase
        let center = centerBase.blended(withFraction: 0.075, of: accent) ?? centerBase
        edge.setFill()
        dirtyRect.fill()
        NSGradient(starting: center, ending: edge)?.draw(fromCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: 0, toCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: max(bounds.width, bounds.height) * 0.54, options: [.drawsAfterEndingLocation])
    }
}

struct SolarCamera {
    static let duration: TimeInterval = 0.78
    private(set) var planet: ASCIIPlanetaryMotion.Planet?
    private(set) var progress: Double = 0
    private var startedAt: TimeInterval?
    private var start = 0.0
    private var end = 0.0
    var isMoving: Bool { startedAt != nil }

    mutating func focus(_ subject: ASCIIPlanetaryMotion.Planet?, at now: TimeInterval, animated: Bool) {
        advance(to: now)
        if let subject, planet != subject {
            planet = subject
            progress = 0
        }
        start = progress
        end = subject == nil ? 0 : 1
        if animated && start != end {
            startedAt = now
        } else {
            settle()
        }
    }

    mutating func advance(to now: TimeInterval) {
        guard let startedAt else { return }
        let length = Self.duration * max(0.32, abs(end - start))
        let portion = min(1, max(0, (now - startedAt) / length))
        let eased = portion * portion * portion * (portion * (6 * portion - 15) + 10)
        progress = start + (end - start) * eased
        if portion == 1 { settle() }
    }

    private mutating func settle() {
        startedAt = nil
        progress = end
        if end == 0 { planet = nil }
    }
}

final class ASCIIArtView: NSView {
    private var birth = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var frameElapsed: TimeInterval = 0
    private(set) var camera = SolarCamera()
    private var desiredHover: ASCIIPlanetaryMotion.Planet?
    private var glowingPlanet: ASCIIPlanetaryMotion.Planet?
    private var hoverStrength = 0.0
    var elapsed: TimeInterval { previewTime ?? frameElapsed }
    var previewTime: TimeInterval? { didSet { refreshFrame() } }
    var solarFocus: ASCIIPlanetaryMotion.Planet? {
        didSet {
            guard oldValue != solarFocus else { return }
            camera.focus(solarFocus, at: ProcessInfo.processInfo.systemUptime,
                         animated: window?.isVisible == true && previewTime == nil && animation == .earth)
            updateTimer()
            refreshFrame()
        }
    }
    var animation: ShieldAnimation = .radioWaves {
        didSet {
            guard oldValue != animation else { return }
            birth = ProcessInfo.processInfo.systemUptime
            frameElapsed = 0
            if animation != .earth {
                camera = SolarCamera()
                desiredHover = nil
                glowingPlanet = nil
                hoverStrength = 0
            }
            updateTimer()
            refreshFrame()
        }
    }

    func hover(_ planet: ASCIIPlanetaryMotion.Planet?) {
        desiredHover = planet
    }

    private func updateHover(interval: TimeInterval) {
        if let glowingPlanet, glowingPlanet != desiredHover {
            hoverStrength = max(0, hoverStrength - interval / 0.16)
            if hoverStrength == 0 { self.glowingPlanet = desiredHover }
        } else if let desiredHover {
            glowingPlanet = desiredHover
            hoverStrength = min(1, hoverStrength + interval / 0.20)
        }
    }

    private func refreshFrame() {
        needsDisplay = true
        (superview as? ShieldBackdrop)?.publishPlanetFrame()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
        refreshFrame()
    }

    private func updateTimer() {
        let isMoving = camera.isMoving
        let interval: TimeInterval = 1.0 / (isMoving ? 60 : (animation == .earth ? 30 : 24))
        if window != nil && timer?.timeInterval == interval { return }
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.previewTime == nil, self.window?.isVisible == true else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let previous = self.frameElapsed
            self.frameElapsed = now - self.birth
            self.camera.advance(to: now)
            self.refreshFrame()
            self.updateHover(interval: max(0, self.frameElapsed - previous))
            if isMoving && !self.camera.isMoving { self.updateTimer() }
        }
        timer.tolerance = isMoving ? 0.001 : 0.008
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        needsDisplay = true
    }

    deinit { timer?.invalidate() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let backdrop = superview as? ShieldBackdrop
        let halo = hoverStrength * hoverStrength * (3 - 2 * hoverStrength)
        ASCIIAnimations.draw(animation, elapsed: elapsed, in: bounds,
                             quietRect: backdrop?.quietArtRect ?? .zero,
                             controls: backdrop?.protectedArtRects ?? [], context: context,
                             focusedPlanet: camera.planet, focusProgress: camera.progress,
                             hoveredPlanet: glowingPlanet, hoverStrength: halo)
    }
}

final class ShieldCodeDisplay: NSView {
    static let errorColor = NSColor(srgbRed: 1, green: 0.42, blue: 0.46, alpha: 1)
    private static let rejectionAnimation = "invalid-code-shake"
    private(set) var isShowingError = false
    var onComplete: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onDigitsChanged: ((String) -> Void)?
    var allowsKeyboardEntry = false

    init(label: String) {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.textField)
        setAccessibilityLabel(label)
        setAccessibilityValue("0 / 6")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var digits = "" {
        didSet {
            setAccessibilityValue("\(digits.count) / 6")
            needsDisplay = true
            onDigitsChanged?(digits)
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 294, height: 48) }
    override var acceptsFirstResponder: Bool { allowsKeyboardEntry }

    override func mouseDown(with event: NSEvent) {
        if allowsKeyboardEntry { window?.makeFirstResponder(self) }
    }

    override func keyDown(with event: NSEvent) {
        guard allowsKeyboardEntry else { return }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
        case 51: deleteDigit()
        default:
            if let digit = event.characters { appendDigit(digit) }
        }
    }

    @objc func paste(_ sender: Any?) { pasteCode(from: .general) }

    func pasteCode(from pasteboard: NSPasteboard) {
        guard allowsKeyboardEntry, let code = pasteboard.string(forType: .string) else { return }
        replaceWithPastedCode(code)
    }

    @discardableResult
    func replaceWithPastedCode(_ text: String) -> Bool {
        guard text.utf8.count <= 64 else { return false }
        let value = text.filter { !$0.isWhitespace }
        guard QRWindow.validCode(value) else { return false }
        clearErrorForRetry()
        digits = value
        onComplete?(value)
        return true
    }

    func appendDigit(_ digit: String) {
        guard digit.utf8.count == 1, digit.utf8.allSatisfy({ (48...57).contains($0) }), digits.count < 6 else { return }
        clearErrorForRetry()
        digits.append(digit)
        if digits.count == 6 { onComplete?(digits) }
    }

    func deleteDigit() {
        clearErrorForRetry()
        if !digits.isEmpty { digits.removeLast() }
    }

    func showInvalidCode() {
        digits = ""
        isShowingError = true
        needsDisplay = true
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let shake = CAKeyframeAnimation(keyPath: "position.x")
            shake.values = [0, -8, 7, -5, 3, 0]
            shake.duration = 0.30
            shake.isAdditive = true
            layer?.add(shake, forKey: Self.rejectionAnimation)
        }
    }

    private func clearErrorForRetry() {
        guard isShowingError else { return }
        isShowingError = false
        layer?.removeAnimation(forKey: Self.rejectionAnimation)
        onRetry?()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let entered = Array(digits)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 25, weight: .medium)
        for index in 0..<6 {
            let rect = NSRect(x: bounds.midX - 147 + CGFloat(index) * 50, y: 1, width: 44, height: 46)
            let box = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
            let current = index == entered.count
            let color = isShowingError ? Self.errorColor : (current ? ShieldDesign.accent : NSColor.labelColor)
            color.withAlphaComponent(current || isShowingError ? 0.12 : 0.045).setFill()
            box.fill()
            color.withAlphaComponent(current || isShowingError ? 0.72 : 0.16).setStroke()
            box.stroke()
            if index < entered.count {
                let value = String(entered[index]) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
                let size = value.size(withAttributes: attributes)
                value.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
            } else {
                color.withAlphaComponent(current ? 0.80 : 0.26).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.midX - 2, y: rect.midY - 2, width: 4, height: 4)).fill()
            }
        }
    }
}
