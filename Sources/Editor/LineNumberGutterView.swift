import AppKit

/// A line number gutter for a TextKit 2 `NSTextView`.
///
/// The gutter is a sibling of the scroll view inside a plain container, not a
/// subview of the scroll view: `NSScrollView` lays out its own subviews through
/// `tile()` and honours neither autoresizing nor Auto Layout for foreign
/// subviews, which left earlier overlay attempts stuck at their initial height.
/// As a sibling in a plain container it sizes normally via constraints.
///
/// It draws numbers per logical line (separated by newlines); a wrapped
/// paragraph keeps a single number at its first visual line. Line geometry comes
/// from the text view's `NSTextLayoutManager`, and the gutter follows the scroll
/// position via the clip view's bounds changes. It never touches the text view's
/// own drawing.
final class LineNumberGutterView: NSView {
    private weak var textView: NSTextView?

    /// Width of the gutter strip in points.
    static let width: CGFloat = 46

    init(textView: NSTextView, clipView: NSClipView) {
        self.textView = textView
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))

        let center = NotificationCenter.default
        clipView.postsBoundsChangedNotifications = true
        center.addObserver(
            self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification, object: clipView)
        textView.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(redraw), name: NSView.frameDidChangeNotification, object: textView)
        center.addObserver(self, selector: #selector(redraw), name: NSText.didChangeNotification, object: textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("LineNumberGutterView does not support NSCoder initialization")
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    @objc func redraw() { needsDisplay = true }

    /// The font used for the line numbers: a true monospaced font (SF Mono) so
    /// they match the monospaced editor text, sized just below the editor font.
    private var numberFont: NSFont {
        let base = textView?.font?.pointSize ?? 13
        return NSFont.monospacedSystemFont(ofSize: max(9, base - 2), weight: .regular)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()

        guard
            let textView,
            let layoutManager = textView.textLayoutManager,
            let contentManager = layoutManager.textContentManager
        else { return }

        let string = textView.string as NSString
        let inset = textView.textContainerInset.height
        // Scroll offset: the y of the first visible point in text view coordinates.
        let visibleMinY = textView.visibleRect.minY

        let attributes: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        var lineNumber = 1
        let documentStart = contentManager.documentRange.location

        layoutManager.enumerateTextLayoutFragments(from: documentStart, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            // Position in the gutter (flipped, so y grows downward from the top).
            let y = inset + frame.minY - visibleMinY
            if y > bounds.height { return false }
            let yBottom = y + frame.height

            if yBottom >= 0 {
                let label = "\(lineNumber)" as NSString
                let size = label.size(withAttributes: attributes)
                let x = bounds.width - size.width - 8
                label.draw(at: NSPoint(x: x, y: y + 1), withAttributes: attributes)
            }

            // Advance the line counter by the number of newlines this fragment
            // spans, so wrapped paragraphs still count as one logical line.
            let start = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            let end = contentManager.offset(from: documentStart, to: fragment.rangeInElement.endLocation)
            if start >= 0, end >= start, end <= string.length {
                let fragmentText = string.substring(with: NSRange(location: start, length: end - start))
                lineNumber += fragmentText.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            } else {
                lineNumber += 1
            }
            return true
        }
    }
}
