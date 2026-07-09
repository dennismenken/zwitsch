import AppKit

/// A horizontal split view hosting the source editor on the left and the
/// rendered preview on the right.
///
/// The split view exposes the two text views it creates so the window
/// controller can wire them into a `SyncEngine`. It applies a sensible minimum
/// width to each pane and a default even split.
final class EditorSplitView: NSSplitView {
    let sourceTextView: SourceTextView
    let previewTextView: PreviewTextView

    private let sourceContainer: NSView
    private let previewScrollView: NSScrollView

    /// Strongly held delegate helper. `NSSplitView.delegate` is weak, and the
    /// split view must never be its own delegate: AppKit's internal
    /// `respondsToSelector:` override consults the delegate, so a self-delegate
    /// recurses endlessly as soon as the responder chain is probed (menu
    /// validation does this on every key equivalent) and crashes with a stack
    /// overflow.
    private let paneConstraints = PaneWidthConstraint()

    init(frame frameRect: NSRect, fontSize: CGFloat = MarkdownHighlighter.defaultBaseSize) {
        let source = SourceTextView.makeScrollable(fontSize: fontSize)
        let preview = PreviewTextView.makeScrollable()
        self.sourceTextView = source.textView
        self.previewTextView = preview.textView
        self.sourceContainer = source.container
        self.previewScrollView = preview.scrollView
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("EditorSplitView does not support NSCoder initialization")
    }

    private func configure() {
        isVertical = true
        dividerStyle = .thin
        arrangesAllSubviews = true
        delegate = paneConstraints
        addArrangedSubview(sourceContainer)
        addArrangedSubview(previewScrollView)
        setHoldingPriority(.defaultLow, forSubviewAt: 0)
        setHoldingPriority(.defaultLow, forSubviewAt: 1)
    }

    /// Positions the divider at the given fraction of the total width.
    func applyInitialSplit(ratio: CGFloat) {
        layoutSubtreeIfNeeded()
        let clamped = min(max(0.2, ratio), 0.8)
        let position = bounds.width * clamped
        setPosition(position, ofDividerAt: 0)
    }

    /// Current x position of the divider, measured as the trailing edge of the
    /// first (source) pane. Used to derive and persist the split ratio.
    var dividerPosition: CGFloat {
        sourceContainer.frame.maxX
    }
}

// MARK: - NSSplitViewDelegate

/// Keeps both panes of the split view at least a minimum width.
@MainActor
private final class PaneWidthConstraint: NSObject, NSSplitViewDelegate {
    func splitView(
        _ splitView: NSSplitView,
        constrainSplitPosition proposedPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let minimum: CGFloat = 240
        let maximum = splitView.bounds.width - minimum
        guard maximum > minimum else { return proposedPosition }
        return min(max(minimum, proposedPosition), maximum)
    }
}
