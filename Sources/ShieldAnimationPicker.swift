import AppKit

/// Uses ordinary shield buttons so it works inside the existing pointer filter.
final class ShieldAnimationPicker: NSView {
    private let toggle = NightActionButton()
    private let panel = NSVisualEffectView()
    private let options: [NightActionButton]
    private let onSelection: (ShieldAnimation) -> Void

    var selected: ShieldAnimation { didSet { refreshSelection() } }

    init(selected: ShieldAnimation, availableWidth: CGFloat, onSelection: @escaping (ShieldAnimation) -> Void) {
        self.selected = selected
        self.onSelection = onSelection
        options = ShieldAnimation.allCases.map { animation in
            let button = NightActionButton()
            button.identifier = NSUserInterfaceItemIdentifier("l10n.\(animation.labelKey)")
            button.isBordered = false
            return button
        }
        super.init(frame: .zero)

        toggle.identifier = NSUserInterfaceItemIdentifier("l10n.shieldAnimations")
        toggle.isBordered = false
        toggle.target = self
        toggle.action = #selector(togglePanel)
        for (index, button) in options.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(choose(_:))
        }

        let columns = availableWidth >= 460 ? 3 : 2
        let rows = stride(from: 0, to: options.count, by: columns).map { start in
            let row = NSStackView(views: Array(options[start..<min(start + columns, options.count)]))
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 6
            return row
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.alignment = .centerX
        grid.spacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        for row in rows { row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true }
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 12
        panel.layer?.masksToBounds = true
        panel.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leftAnchor.constraint(equalTo: panel.leftAnchor, constant: 8),
            grid.rightAnchor.constraint(equalTo: panel.rightAnchor, constant: -8),
            grid.topAnchor.constraint(equalTo: panel.topAnchor, constant: 8),
            grid.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8)
        ])
        let stack = NSStackView(views: [toggle, panel])
        stack.orientation = .vertical
        stack.alignment = AppPreferences.isRTL ? .leading : .trailing
        stack.spacing = 8
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leftAnchor.constraint(equalTo: leftAnchor),
            stack.rightAnchor.constraint(equalTo: rightAnchor)
        ])
        panel.isHidden = true
        refreshSelection()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshSelection() {
        toggle.title = L10n.text("shieldAnimations")
        toggle.setAccessibilityValue(L10n.text(selected.labelKey))
        for (button, animation) in zip(options, ShieldAnimation.allCases) {
            button.title = L10n.text(animation.labelKey)
            button.emphasized = animation == selected
            button.setAccessibilityValue(animation == selected ? 1 : 0)
        }
    }

    @objc private func togglePanel() {
        panel.isHidden.toggle()
        toggle.emphasized = !panel.isHidden
    }

    @objc private func choose(_ sender: NSButton) {
        selected = ShieldAnimation.allCases[sender.tag]
        panel.isHidden = true
        toggle.emphasized = false
        onSelection(selected)
    }
}
