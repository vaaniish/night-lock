import AppKit

/// Uses ordinary shield buttons so appearance controls work through the pointer filter.
final class ShieldAnimationPicker: NSView {
    private enum Panel { case animation, accent }

    private let animationToggle = NightActionButton()
    private let accentToggle = NightActionButton()
    private let animationPanel: NSVisualEffectView
    private let accentPanel: NSVisualEffectView
    private let animationOptions: [NightActionButton]
    private let accentOptions: [NightActionButton]
    private let onAnimation: (ShieldAnimation) -> Void
    private let onAccent: (InterfaceAccent) -> Void
    private let showsAccentTitle: Bool
    private var openPanel: Panel?

    private var selected: ShieldAnimation

    init(selected: ShieldAnimation, availableWidth: CGFloat,
         onAnimation: @escaping (ShieldAnimation) -> Void, onAccent: @escaping (InterfaceAccent) -> Void) {
        self.selected = selected
        self.onAnimation = onAnimation
        self.onAccent = onAccent
        showsAccentTitle = availableWidth >= 330
        animationOptions = ShieldAnimation.allCases.map { Self.option($0.labelKey) }
        accentOptions = InterfaceAccent.allCases.map { Self.option($0.labelKey) }
        animationPanel = Self.makePanel(animationOptions, columns: availableWidth >= 198 ? 2 : 1)
        accentPanel = Self.makePanel(accentOptions, columns: availableWidth >= 220 ? 4 : availableWidth >= 166 ? 3 : 2)
        super.init(frame: .zero)

        animationToggle.identifier = NSUserInterfaceItemIdentifier("l10n.shieldAnimations")
        animationToggle.isBordered = false
        animationToggle.target = self
        animationToggle.action = #selector(toggleAnimations)
        accentToggle.identifier = NSUserInterfaceItemIdentifier("l10n.accent")
        accentToggle.isBordered = false
        accentToggle.image = Self.swatchIcon
        accentToggle.target = self
        accentToggle.action = #selector(toggleAccents)
        for (index, button) in animationOptions.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(chooseAnimation(_:))
        }
        for (index, button) in accentOptions.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(chooseAccent(_:))
        }

        let toggles = NSStackView(views: AppPreferences.isRTL ? [accentToggle, animationToggle] : [animationToggle, accentToggle])
        toggles.orientation = .horizontal
        toggles.userInterfaceLayoutDirection = .leftToRight
        toggles.alignment = .centerY
        toggles.spacing = 6
        let stack = NSStackView(views: [toggles, animationPanel, accentPanel])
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
        show(nil)
        refreshSelection()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let swatchIcon = icon("circle.fill")
    private static let selectedSwatchIcon = icon("checkmark.circle.fill")

    private static func icon(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
    }

    private static func option(_ key: String) -> NightActionButton {
        let button = NightActionButton()
        button.identifier = NSUserInterfaceItemIdentifier("l10n.\(key)")
        button.isBordered = false
        return button
    }

    private static func makePanel(_ options: [NightActionButton], columns: Int) -> NSVisualEffectView {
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
        let panel = NSVisualEffectView()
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
        return panel
    }

    func refreshSelection() {
        animationToggle.title = L10n.text("shieldAnimations")
        animationToggle.setAccessibilityValue(L10n.text(selected.labelKey))
        let accent = AppPreferences.accent
        let accentTitle = L10n.text("accent")
        accentToggle.title = showsAccentTitle ? accentTitle : ""
        accentToggle.toolTip = accentTitle
        accentToggle.setAccessibilityLabel(accentTitle)
        accentToggle.setAccessibilityValue(L10n.text(accent.labelKey))
        accentToggle.imagePosition = showsAccentTitle ? (AppPreferences.isRTL ? .imageRight : .imageLeft) : .imageOnly
        accentToggle.idleIconColor = openPanel == .accent ? nil : accent.color
        for (button, animation) in zip(animationOptions, ShieldAnimation.allCases) {
            button.title = L10n.text(animation.labelKey)
            button.emphasized = animation == selected
            button.setAccessibilityValue(animation == selected ? 1 : 0)
        }
        for (button, option) in zip(accentOptions, InterfaceAccent.allCases) {
            let isSelected = option == accent
            let title = L10n.text(option.labelKey)
            button.title = ""
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityValue(isSelected ? 1 : 0)
            button.image = isSelected ? Self.selectedSwatchIcon : Self.swatchIcon
            button.imagePosition = .imageOnly
            button.emphasized = isSelected
            button.idleIconColor = isSelected ? nil : option.color
        }
    }

    private func show(_ panel: Panel?) {
        openPanel = panel
        animationPanel.isHidden = panel != .animation
        accentPanel.isHidden = panel != .accent
        animationToggle.emphasized = panel == .animation
        accentToggle.emphasized = panel == .accent
        accentToggle.idleIconColor = panel == .accent ? nil : AppPreferences.accent.color
    }

    @objc private func toggleAnimations() { show(openPanel == .animation ? nil : .animation) }
    @objc private func toggleAccents() { show(openPanel == .accent ? nil : .accent) }

    @objc private func chooseAnimation(_ sender: NSButton) {
        selected = ShieldAnimation.allCases[sender.tag]
        show(nil)
        refreshSelection()
        onAnimation(selected)
    }

    @objc private func chooseAccent(_ sender: NSButton) {
        show(nil)
        onAccent(InterfaceAccent.allCases[sender.tag])
    }
}
