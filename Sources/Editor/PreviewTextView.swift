import AppKit

/// The rendered preview pane: a TextKit 2 backed `NSTextView` that displays the
/// styled Markdown produced by `MarkdownRenderer`.
///
/// The preview is a projection of the canonical source `S`: it is not typed into
/// directly. It stays selectable so the bubble toolbar can format the selection
/// (which edits `S`), and a plain click reports the clicked location through
/// `onCaretClick` so the window controller can move the source caret to the
/// matching place in `S`. Free-form typing is intentionally disabled, because a
/// reliable character-precise round trip from rendered text back to Markdown is
/// not achievable here; editing happens in the source pane.
final class PreviewTextView: NSTextView {
    /// Invoked on a plain click (a mouse-up that left an empty selection) with the
    /// clicked visible location, so the controller can mirror the caret into the
    /// source pane. Not called for drag selections.
    var onCaretClick: ((Int) -> Void)?

    /// Convenience factory configuring a scrollable, selectable preview.
    static func makeScrollable() -> (scrollView: NSScrollView, textView: PreviewTextView) {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let contentSize = scrollView.contentSize
        let textView = PreviewTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.configureDefaults()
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
        return (scrollView, textView)
    }

    private func configureDefaults() {
        // The preview is read-only for typing but selectable, so the bubble
        // toolbar can format selections and clicks can mirror the caret.
        isEditable = false
        isSelectable = true
        isRichText = true
        allowsUndo = false
        textContainerInset = NSSize(width: 12, height: 12)
        linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .cursor: NSCursor.pointingHand,
        ]
    }

    /// Replaces the displayed content with a freshly rendered attributed string.
    func setRendered(_ attributed: NSAttributedString) {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        storage.setAttributedString(attributed)
        storage.endEditing()
        needsDisplay = true
    }

    /// Reports a plain click (no drag selection) so the controller can move the
    /// source caret to the matching location in `S`.
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let selection = selectedRange()
        if selection.length == 0 {
            onCaretClick?(selection.location)
        }
    }

    /// Draws blockquote accent bars and thematic-break rules behind the text by
    /// reading the renderer's custom attributes. Decoration is purely visual; the
    /// attributed content itself is never modified here.
    override func draw(_ dirtyRect: NSRect) {
        drawBlockDecorations()
        super.draw(dirtyRect)
    }

    /// Draws block decorations through the TextKit 2 layout stack so the view is
    /// never forced into the TextKit 1 compatibility mode.
    ///
    /// Accessing `layoutManager` (NSLayoutManager) on a TextKit 2 backed view
    /// silently downgrades it to TextKit 1. To stay on TextKit 2 the geometry is
    /// derived from `NSTextLayoutFragment` frames obtained through the view's
    /// `textLayoutManager`, mapping the attributed-string character ranges to
    /// `NSTextRange` via the content manager.
    private func drawBlockDecorations() {
        guard
            let storage = textStorage,
            let layoutManager = textLayoutManager,
            let contentManager = layoutManager.textContentManager
        else { return }

        let origin = textContainerOrigin
        let fullRange = NSRange(location: 0, length: storage.length)

        storage.enumerateAttribute(
            MarkdownRenderer.blockquoteDepthAttribute, in: fullRange, options: []
        ) { value, range, _ in
            guard let depth = value as? Int, depth > 0 else { return }
            self.enumerateLayoutFragmentFrames(
                forCharacterRange: range,
                layoutManager: layoutManager,
                contentManager: contentManager
            ) { frame in
                for level in 1...depth {
                    let barX = origin.x + 8 + CGFloat(level - 1) * 16
                    let bar = NSRect(
                        x: barX,
                        y: frame.minY + origin.y,
                        width: 3,
                        height: frame.height
                    )
                    NSColor.tertiaryLabelColor.setFill()
                    bar.fill()
                }
            }
        }

        storage.enumerateAttribute(
            MarkdownRenderer.thematicBreakAttribute, in: fullRange, options: []
        ) { value, range, _ in
            guard (value as? Bool) == true else { return }
            self.enumerateLayoutFragmentFrames(
                forCharacterRange: range,
                layoutManager: layoutManager,
                contentManager: contentManager
            ) { frame in
                let y = frame.midY + origin.y
                let line = NSRect(
                    x: origin.x,
                    y: y,
                    width: self.bounds.width - 2 * origin.x,
                    height: 1
                )
                NSColor.separatorColor.setFill()
                line.fill()
            }
        }
    }

    /// Invokes `body` with the layout-fragment frame (in the view's coordinate
    /// space) of every text layout fragment overlapping `characterRange`.
    private func enumerateLayoutFragmentFrames(
        forCharacterRange characterRange: NSRange,
        layoutManager: NSTextLayoutManager,
        contentManager: NSTextContentManager,
        body: (NSRect) -> Void
    ) {
        guard
            let documentStart = contentManager.location(
                contentManager.documentRange.location,
                offsetBy: characterRange.location
            ),
            let documentEnd = contentManager.location(
                documentStart,
                offsetBy: characterRange.length
            ),
            let textRange = NSTextRange(location: documentStart, end: documentEnd)
        else { return }

        layoutManager.enumerateTextLayoutFragments(
            from: textRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            // Stop once we pass the end of the requested range.
            if fragment.rangeInElement.location.compare(textRange.endLocation) == .orderedDescending {
                return false
            }
            body(fragment.layoutFragmentFrame)
            // Continue while the fragment still precedes the range end.
            return fragment.rangeInElement.endLocation.compare(textRange.endLocation) == .orderedAscending
        }
    }
}
