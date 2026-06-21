import AppKit

/// The editable source pane: a TextKit 2 backed `NSTextView` that holds the
/// literal Markdown string.
///
/// This view owns no model state beyond the text itself. The canonical source
/// lives in the text storage; highlighting decorates it in place without
/// changing characters. The window controller observes edits and persists them.
final class SourceTextView: NSTextView {
    /// The engine that owns the canonical source. The view reports its full text
    /// here on every edit; the engine decides how to project the change. The
    /// reference is weak to avoid a retain cycle through the split view hierarchy.
    weak var syncEngine: SyncEngine?

    /// The line number gutter overlay, refreshed whenever this view re-lays-out
    /// (content set, edits, font changes) so the numbers never lag behind a
    /// change until the next scroll. Weak to avoid a retain cycle.
    weak var gutterView: LineNumberGutterView?

    /// Convenience factory configuring a scrollable, monospaced source editor
    /// with a line number gutter.
    ///
    /// The returned `container` holds the gutter and the scroll view side by side
    /// via Auto Layout. The gutter must be a sibling of the scroll view (not a
    /// subview of it), because `NSScrollView` lays out its own subviews and
    /// ignores layout for foreign ones, which would leave the gutter stuck at its
    /// initial height.
    static func makeScrollable(fontSize: CGFloat = MarkdownHighlighter.defaultBaseSize)
        -> (container: NSView, textView: SourceTextView)
    {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let contentSize = scrollView.contentSize
        let textView = SourceTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.configureDefaults(fontSize: fontSize)
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: contentSize.width,
            height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView

        let gutter = LineNumberGutterView(textView: textView, clipView: scrollView.contentView)
        textView.gutterView = gutter

        let container = NSView()
        gutter.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(gutter)
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: container.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            gutter.widthAnchor.constraint(equalToConstant: LineNumberGutterView.width),
            scrollView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])

        return (container, textView)
    }

    private func configureDefaults(fontSize: CGFloat) {
        isEditable = true
        isSelectable = true
        isRichText = false
        allowsUndo = true
        usesFindBar = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        smartInsertDeleteEnabled = false
        font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textContainerInset = NSSize(width: 8, height: 8)
        typingAttributes = MarkdownHighlighter.baseAttributes(size: fontSize)
    }

    /// Reports every user edit to the sync engine as the new full source text.
    ///
    /// Programmatic projections from the engine set the string directly and are
    /// suppressed by the engine's own re-entrancy guard, so this override only
    /// forwards genuine user input. The literal text of the view is the source
    /// of truth here; the engine derives the rendered preview from it.
    override func didChangeText() {
        super.didChangeText()
        gutterView?.needsDisplay = true
        syncEngine?.sourceDidChange(fullText: string)
    }

    /// Refreshes the gutter on every layout pass, which is the reliable signal
    /// that the text geometry changed (content set programmatically, edits, font
    /// changes). Scrolling is covered separately by the gutter's clip-bounds
    /// observer.
    override func layout() {
        super.layout()
        gutterView?.needsDisplay = true
    }
}
