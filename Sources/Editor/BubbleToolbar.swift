import AppKit

/// Formatting actions that the bubble toolbar can request.
///
/// The toolbar is intentionally model-free: it reports the chosen action to its
/// delegate, which applies the corresponding `MarkdownCommands` transform to the
/// canonical source.
enum BubbleToolbarAction: Sendable {
    case bold
    case italic
    case strikethrough
    case inlineCode
    case heading(level: Int)
    case blockquote
    case unorderedList
    case orderedList
    case link
}

/// Receives bubble toolbar actions.
///
/// The toolbar lives in the AppKit main-actor world, so the delegate callback is
/// delivered on the main actor; the protocol is annotated accordingly to keep
/// conformances free of actor-isolation warnings.
@MainActor
protocol BubbleToolbarDelegate: AnyObject {
    func bubbleToolbar(_ toolbar: BubbleToolbar, didTrigger action: BubbleToolbarAction)
}

/// A floating, borderless panel that presents inline formatting controls near
/// the current text selection (a "bubble" toolbar).
///
/// The panel is a non-activating utility window so interacting with it does not
/// steal first responder from the editor. It positions itself above a supplied
/// rect and forwards button taps to its delegate.
final class BubbleToolbar: NSPanel {
    weak var toolbarDelegate: BubbleToolbarDelegate?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 36),
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: true
        )
        configurePanel()
        buildContent()
    }

    /// A bubble toolbar must never become key; it floats over the editor.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows the toolbar centered horizontally above `rect`, expressed in the
    /// screen coordinate space, and ordered in front without activating.
    func present(above rect: NSRect, relativeTo parent: NSWindow?) {
        guard let contentView else { return }
        let size = contentView.fittingSize
        setContentSize(size)
        let originX = rect.midX - size.width / 2
        let originY = rect.maxY + 8
        setFrameOrigin(NSPoint(x: originX, y: originY))
        if let parent {
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    /// Hides the toolbar and detaches it from any parent window.
    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    // MARK: - Construction

    private func configurePanel() {
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    private func buildContent() {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(makeButton(symbol: "bold", label: "Fett", action: #selector(handleBold)))
        stack.addArrangedSubview(makeButton(symbol: "italic", label: "Kursiv", action: #selector(handleItalic)))
        stack.addArrangedSubview(
            makeButton(symbol: "strikethrough", label: "Durchgestrichen", action: #selector(handleStrikethrough)))
        stack.addArrangedSubview(
            makeButton(symbol: "chevron.left.forwardslash.chevron.right", label: "Code", action: #selector(handleCode)))
        stack.addArrangedSubview(makeHeadingButton())
        stack.addArrangedSubview(makeButton(symbol: "text.quote", label: "Zitat", action: #selector(handleQuote)))
        stack.addArrangedSubview(makeButton(symbol: "list.bullet", label: "Liste", action: #selector(handleUnordered)))
        stack.addArrangedSubview(
            makeButton(symbol: "list.number", label: "Nummerierte Liste", action: #selector(handleOrdered)))
        stack.addArrangedSubview(makeButton(symbol: "link", label: "Link", action: #selector(handleLink)))

        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])

        contentView = background
    }

    private func makeButton(symbol: String, label: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        let button = NSButton(image: image ?? NSImage(), target: self, action: action)
        button.bezelStyle = .accessoryBar
        button.isBordered = false
        button.toolTip = label
        button.setButtonType(.momentaryPushIn)
        return button
    }

    /// Builds the heading control as a pull-down button offering H1, H2 and H3.
    private func makeHeadingButton() -> NSButton {
        let image = NSImage(systemSymbolName: "number", accessibilityDescription: "Ueberschrift")
        let button = NSButton(image: image ?? NSImage(), target: nil, action: nil)
        button.bezelStyle = .accessoryBar
        button.isBordered = false
        button.toolTip = "Ueberschrift"
        button.setButtonType(.momentaryPushIn)

        let menu = NSMenu()
        for level in 1...3 {
            let item = NSMenuItem(
                title: "Ueberschrift \(level)",
                action: #selector(handleHeadingMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = level
            menu.addItem(item)
        }
        // Show the menu immediately on press, anchored to the button.
        button.menu = menu
        button.target = self
        button.action = #selector(showHeadingMenu(_:))
        return button
    }

    // MARK: - Actions

    @objc private func handleBold() { send(.bold) }
    @objc private func handleItalic() { send(.italic) }
    @objc private func handleStrikethrough() { send(.strikethrough) }
    @objc private func handleCode() { send(.inlineCode) }
    @objc private func handleQuote() { send(.blockquote) }
    @objc private func handleUnordered() { send(.unorderedList) }
    @objc private func handleOrdered() { send(.orderedList) }
    @objc private func handleLink() { send(.link) }

    @objc private func showHeadingMenu(_ sender: NSButton) {
        guard let menu = sender.menu else { return }
        let point = NSPoint(x: 0, y: sender.bounds.height)
        menu.popUp(positioning: nil, at: point, in: sender)
    }

    @objc private func handleHeadingMenu(_ sender: NSMenuItem) {
        send(.heading(level: sender.tag))
    }

    private func send(_ action: BubbleToolbarAction) {
        toolbarDelegate?.bubbleToolbar(self, didTrigger: action)
    }
}
