import AppKit
import Markdown

/// Applies syntax highlighting to the literal Markdown source shown in the
/// source editor.
///
/// Highlighting decorates the existing characters of the text storage in place;
/// it never inserts, removes, or rewrites them. The source string therefore
/// stays byte-for-byte identical, satisfying the canonical-source invariant.
/// The highlighter parses the source to locate node ranges and then assigns
/// fonts and colors over the corresponding UTF-16 ranges.
enum MarkdownHighlighter {
    /// The base source font size the decoration sizes are derived from.
    static let defaultBaseSize: CGFloat = 13

    /// Applies highlighting attributes to `textStorage`, whose string content is
    /// assumed to equal `source`. All decoration sizes scale relative to
    /// `baseSize` so the configured editor font size is honoured consistently.
    static func apply(to textStorage: NSTextStorage, source: String, baseSize: CGFloat = defaultBaseSize) {
        let nsSource = source as NSString
        let fullRange = NSRange(location: 0, length: nsSource.length)
        textStorage.beginEditing()
        // Reset to the base monospaced appearance before decorating.
        textStorage.setAttributes(baseAttributes(size: baseSize), range: fullRange)

        let document = Document(parsing: source)
        var highlighter = Highlighter(source: source, textStorage: textStorage, baseSize: baseSize)
        highlighter.walk(document)
        highlighter.highlightLineMarkers()

        textStorage.endEditing()
    }

    /// Base attributes for source text: a monospaced font at `size` and the label
    /// color.
    static func baseAttributes(size: CGFloat = defaultBaseSize) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
    }
}

/// Visits a parsed document and decorates the backing source ranges.
private struct Highlighter {
    let source: String
    let nsSource: NSString
    let textStorage: NSTextStorage
    let lineIndex: SourceLineIndex
    /// Base source font size; decoration sizes are derived relative to it.
    let baseSize: CGFloat

    init(source: String, textStorage: NSTextStorage, baseSize: CGFloat) {
        self.source = source
        self.nsSource = source as NSString
        self.textStorage = textStorage
        self.lineIndex = SourceLineIndex(source: source)
        self.baseSize = baseSize
    }

    /// Scales a size that was authored against the default base of 13pt to the
    /// active base size, preserving the relative emphasis of decorations.
    private func scaled(_ size: CGFloat) -> CGFloat {
        size * (baseSize / MarkdownHighlighter.defaultBaseSize)
    }

    mutating func walk(_ markup: Markup) {
        decorate(markup)
        for child in markup.children {
            walk(child)
        }
    }

    private func decorate(_ markup: Markup) {
        guard let range = nsRange(of: markup) else { return }
        switch markup {
        case let heading as Heading:
            let size: CGFloat = scaled(heading.level <= 2 ? 16 : 14)
            addFont(NSFont.monospacedSystemFont(ofSize: size, weight: .bold), range: range)
            addColor(.controlAccentColor, range: range)
        case is Strong:
            addFont(NSFont.monospacedSystemFont(ofSize: scaled(13), weight: .bold), range: range)
        case is Emphasis:
            addTrait(.italicFontMask, range: range)
        case is Strikethrough:
            textStorage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            addColor(.secondaryLabelColor, range: range)
        case is InlineCode:
            addColor(.systemGreen, range: range)
        case is CodeBlock:
            addColor(.systemGreen, range: range)
            textStorage.addAttribute(
                .backgroundColor,
                value: NSColor.textBackgroundColor.blended(withFraction: 0.06, of: .labelColor)
                    ?? NSColor.textBackgroundColor,
                range: range
            )
        case is Link:
            addColor(.linkColor, range: range)
        case is BlockQuote:
            addColor(.secondaryLabelColor, range: range)
        default:
            break
        }
    }

    /// Colors the leading list, ordered-list, and blockquote markers per line.
    ///
    /// swift-markdown reports list item and quote ranges over the whole element,
    /// so the marker characters themselves are tinted here by scanning each line
    /// for its leading syntax. This is a read-only attribute pass over existing
    /// characters; it never alters the text.
    func highlightLineMarkers() {
        var lineStart = 0
        let length = nsSource.length
        while lineStart < length {
            let lineRange = nsSource.lineRange(for: NSRange(location: lineStart, length: 0))
            colorLeadingMarker(in: lineRange)
            lineStart = lineRange.location + lineRange.length
            if lineRange.length == 0 { break }
        }
    }

    private func colorLeadingMarker(in lineRange: NSRange) {
        let line = nsSource.substring(with: lineRange) as NSString
        var index = 0
        // Skip leading spaces so indented list items still match.
        while index < line.length, line.character(at: index) == 0x20 { index += 1 }
        guard index < line.length else { return }
        let first = line.character(at: index)

        // Blockquote marker '>'.
        if first == 0x3E {
            let markerRange = NSRange(location: lineRange.location + index, length: 1)
            addColor(.tertiaryLabelColor, range: markerRange)
            return
        }
        // Unordered bullet '-', '*', '+' followed by a space.
        if first == 0x2D || first == 0x2A || first == 0x2B,
            index + 1 < line.length, line.character(at: index + 1) == 0x20
        {
            let markerRange = NSRange(location: lineRange.location + index, length: 1)
            addColor(.controlAccentColor, range: markerRange)
            return
        }
        // Ordered marker 'N.' or 'N)'.
        var digitEnd = index
        while digitEnd < line.length, isDigit(line.character(at: digitEnd)) { digitEnd += 1 }
        if digitEnd > index, digitEnd < line.length {
            let delimiter = line.character(at: digitEnd)
            if delimiter == 0x2E || delimiter == 0x29,
                digitEnd + 1 < line.length, line.character(at: digitEnd + 1) == 0x20
            {
                let markerRange = NSRange(
                    location: lineRange.location + index,
                    length: digitEnd - index + 1
                )
                addColor(.controlAccentColor, range: markerRange)
            }
        }
    }

    // MARK: - Attribute helpers

    private func addFont(_ font: NSFont, range: NSRange) {
        textStorage.addAttribute(.font, value: font, range: range)
    }

    private func addColor(_ color: NSColor, range: NSRange) {
        textStorage.addAttribute(.foregroundColor, value: color, range: range)
    }

    private func addTrait(_ trait: NSFontTraitMask, range: NSRange) {
        textStorage.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
            let current = (value as? NSFont) ?? NSFont.monospacedSystemFont(ofSize: baseSize, weight: .regular)
            let converted = NSFontManager.shared.convert(current, toHaveTrait: trait)
            textStorage.addAttribute(.font, value: converted, range: subRange)
        }
    }

    private func isDigit(_ unit: unichar) -> Bool {
        unit >= 0x30 && unit <= 0x39
    }

    private func nsRange(of markup: Markup) -> NSRange? {
        guard let range = markup.range else { return nil }
        let start = lineIndex.utf16Offset(for: range.lowerBound)
        let end = lineIndex.utf16Offset(for: range.upperBound)
        guard end >= start, start >= 0, end <= nsSource.length else { return nil }
        return NSRange(location: start, length: end - start)
    }
}
