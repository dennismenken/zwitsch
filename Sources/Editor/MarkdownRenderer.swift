import AppKit
import Markdown

/// Renders a literal Markdown source string into a styled `NSAttributedString`
/// for the preview pane and produces a `SourceMap` for synchronization.
///
/// The renderer treats the source string as read-only truth: it parses with
/// swift-markdown purely to discover structure and the source ranges of nodes,
/// then emits a styled visible representation. It never serializes the AST back
/// into Markdown, so the canonical source can never be corrupted by rendering.
enum MarkdownRenderer {
    /// Custom attribute marking a rendered blockquote run, used by the preview
    /// view to draw a left accent bar. The value is the (1-based) nesting depth.
    static let blockquoteDepthAttribute = NSAttributedString.Key("de.init4.markdown.blockquoteDepth")

    /// Custom attribute marking a rendered thematic break line so the preview can
    /// draw a horizontal rule across the run.
    static let thematicBreakAttribute = NSAttributedString.Key("de.init4.markdown.thematicBreak")

    /// Result of a render pass: the visible attributed string and the map that
    /// ties visible locations back to source offsets.
    struct RenderResult {
        var attributedString: NSAttributedString
        var sourceMap: SourceMap
    }

    /// The base body font size the preview sizes are derived from.
    static let defaultBodySize: CGFloat = 13

    /// Renders `source` into a styled attributed string and a source map.
    ///
    /// All font sizes scale relative to `bodySize` so the configured editor font
    /// size is reflected in the preview as well as the source pane.
    static func render(_ source: String, bodySize: CGFloat = defaultBodySize) -> RenderResult {
        let document = Document(parsing: source)
        var builder = AttributedStringBuilder(source: source, bodySize: bodySize)
        builder.visitDocument(document)
        let attributed = builder.finalize()
        let sourceMap = SourceMap(
            segments: builder.segments,
            sourceLength: (source as NSString).length,
            visibleLength: attributed.length,
            rendered: attributed
        )
        return RenderResult(attributedString: attributed, sourceMap: sourceMap)
    }
}

/// Walks a parsed Markdown document and accumulates a styled attributed string
/// while recording source-to-visible segment correspondences.
private struct AttributedStringBuilder {
    let source: String
    /// Base body font size; all other sizes derive relative to it.
    let bodySize: CGFloat
    private let lineIndex: SourceLineIndex
    private let result = NSMutableAttributedString()
    private(set) var segments: [SourceMap.Segment] = []

    init(source: String, bodySize: CGFloat) {
        self.source = source
        self.bodySize = bodySize
        self.lineIndex = SourceLineIndex(source: source)
    }

    /// Scales a size authored against the default 13pt body to the active body
    /// size, preserving the relative scale of headings and code.
    private func scaled(_ size: CGFloat) -> CGFloat {
        size * (bodySize / MarkdownRenderer.defaultBodySize)
    }

    mutating func finalize() -> NSAttributedString {
        NSAttributedString(attributedString: result)
    }

    mutating func visitDocument(_ document: Document) {
        var first = true
        for child in document.children {
            if !first { appendBlockSeparator() }
            first = false
            visitBlock(child, indent: 0, quoteDepth: 0)
        }
    }

    // MARK: - Block elements

    private mutating func visitBlock(_ markup: Markup, indent: CGFloat, quoteDepth: Int) {
        switch markup {
        case let heading as Heading:
            appendHeading(heading, indent: indent, quoteDepth: quoteDepth)
        case let paragraph as Paragraph:
            appendParagraph(paragraph, indent: indent, quoteDepth: quoteDepth)
        case let codeBlock as CodeBlock:
            appendCodeBlock(codeBlock, indent: indent, quoteDepth: quoteDepth)
        case let quote as BlockQuote:
            appendBlockQuote(quote, indent: indent, quoteDepth: quoteDepth)
        case let list as UnorderedList:
            appendUnorderedList(list, indent: indent, quoteDepth: quoteDepth)
        case let list as OrderedList:
            appendOrderedList(list, indent: indent, quoteDepth: quoteDepth)
        case let table as Table:
            appendTable(table, indent: indent, quoteDepth: quoteDepth)
        case is ThematicBreak:
            appendThematicBreak()
        case let html as HTMLBlock:
            appendMonospaceBlock(html.rawHTML, indent: indent, quoteDepth: quoteDepth, source: html)
        case let container as BlockContainer:
            for child in container.children { visitBlock(child, indent: indent, quoteDepth: quoteDepth) }
        default:
            break
        }
    }

    private mutating func appendHeading(_ heading: Heading, indent: CGFloat, quoteDepth: Int) {
        let visibleStart = result.length
        let font = headingFont(level: heading.level)
        appendInline(children: heading.children, baseFont: font, indent: indent, quoteDepth: quoteDepth)
        appendNewline(font: font, indent: indent, quoteDepth: quoteDepth)
        recordSegment(for: heading, visibleStart: visibleStart)
    }

    private mutating func appendParagraph(_ paragraph: Paragraph, indent: CGFloat, quoteDepth: Int) {
        let visibleStart = result.length
        appendInline(children: paragraph.children, baseFont: bodyFont(), indent: indent, quoteDepth: quoteDepth)
        appendNewline(font: bodyFont(), indent: indent, quoteDepth: quoteDepth)
        recordSegment(for: paragraph, visibleStart: visibleStart)
    }

    private mutating func appendCodeBlock(_ codeBlock: CodeBlock, indent: CGFloat, quoteDepth: Int) {
        let visibleStart = result.length
        let paragraph = blockParagraphStyle(indent: indent + 12)
        if let language = codeBlock.language, !language.isEmpty {
            var labelAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: scaled(11), weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            applyQuoteDepth(quoteDepth, to: &labelAttributes)
            result.append(NSAttributedString(string: language + "\n", attributes: labelAttributes))
        }
        var attributes = monospaceAttributes()
        attributes[.backgroundColor] = codeBackgroundColor()
        attributes[.paragraphStyle] = paragraph
        applyQuoteDepth(quoteDepth, to: &attributes)
        var code = codeBlock.code
        if code.hasSuffix("\n") { code.removeLast() }
        result.append(NSAttributedString(string: code, attributes: attributes))
        appendNewline(font: monospaceFont(), indent: indent, quoteDepth: quoteDepth)
        recordSegment(for: codeBlock, visibleStart: visibleStart)
    }

    private mutating func appendMonospaceBlock(
        _ text: String, indent: CGFloat, quoteDepth: Int, source markup: Markup
    ) {
        let visibleStart = result.length
        var attributes = monospaceAttributes()
        attributes[.paragraphStyle] = blockParagraphStyle(indent: indent)
        applyQuoteDepth(quoteDepth, to: &attributes)
        var content = text
        if content.hasSuffix("\n") { content.removeLast() }
        result.append(NSAttributedString(string: content, attributes: attributes))
        appendNewline(font: monospaceFont(), indent: indent, quoteDepth: quoteDepth)
        recordSegment(for: markup, visibleStart: visibleStart)
    }

    private mutating func appendBlockQuote(_ quote: BlockQuote, indent: CGFloat, quoteDepth: Int) {
        let depth = quoteDepth + 1
        var first = true
        for child in quote.children {
            if !first { appendBlockSeparator(quoteDepth: depth, indent: indent + 16) }
            first = false
            visitBlock(child, indent: indent + 16, quoteDepth: depth)
        }
    }

    private mutating func appendUnorderedList(_ list: UnorderedList, indent: CGFloat, quoteDepth: Int) {
        for item in list.listItems {
            appendListItem(item, marker: "•  ", indent: indent, quoteDepth: quoteDepth)
        }
    }

    private mutating func appendOrderedList(_ list: OrderedList, indent: CGFloat, quoteDepth: Int) {
        var number = Int(list.startIndex)
        for item in list.listItems {
            appendListItem(item, marker: "\(number).  ", indent: indent, quoteDepth: quoteDepth)
            number += 1
        }
    }

    private mutating func appendListItem(
        _ item: ListItem, marker: String, indent: CGFloat, quoteDepth: Int
    ) {
        let visibleStart = result.length
        var markerAttributes: [NSAttributedString.Key: Any] = [
            .font: bodyFont(),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: blockParagraphStyle(indent: indent + 16),
        ]
        applyQuoteDepth(quoteDepth, to: &markerAttributes)

        var emittedMarker = false
        for child in item.children {
            if let paragraph = child as? Paragraph {
                if !emittedMarker {
                    result.append(NSAttributedString(string: marker, attributes: markerAttributes))
                    emittedMarker = true
                }
                appendInline(
                    children: paragraph.children,
                    baseFont: bodyFont(),
                    indent: indent + 16,
                    quoteDepth: quoteDepth
                )
                appendNewline(font: bodyFont(), indent: indent + 16, quoteDepth: quoteDepth)
            } else {
                // Nested lists and other blocks render one level deeper.
                visitBlock(child, indent: indent + 16, quoteDepth: quoteDepth)
            }
        }
        if !emittedMarker {
            result.append(NSAttributedString(string: marker, attributes: markerAttributes))
            appendNewline(font: bodyFont(), indent: indent + 16, quoteDepth: quoteDepth)
        }
        recordSegment(for: item, visibleStart: visibleStart)
    }

    private mutating func appendTable(_ table: Table, indent: CGFloat, quoteDepth: Int) {
        let visibleStart = result.length
        var attributes = monospaceAttributes()
        attributes[.paragraphStyle] = blockParagraphStyle(indent: indent)
        applyQuoteDepth(quoteDepth, to: &attributes)

        func renderRow(_ cells: [String]) -> String {
            "| " + cells.joined(separator: " | ") + " |"
        }

        // Escape any literal pipe in a cell so it is not mistaken for a column
        // separator in the rendered table; a backslash directly before it is also
        // escaped so the pipe stays visually distinct from a real boundary.
        func escapeCell(_ text: String) -> String {
            text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "|", with: "\\|")
        }

        let headerCells: [String] = table.head.cells.map { escapeCell(plainText(of: $0)) }
        result.append(NSAttributedString(string: renderRow(headerCells) + "\n", attributes: attributes))
        let separator =
            "| "
            + headerCells.map { String(repeating: "-", count: max(3, $0.count)) }
            .joined(separator: " | ") + " |"
        result.append(NSAttributedString(string: separator + "\n", attributes: attributes))
        for row in table.body.rows {
            let cells: [String] = row.cells.map { escapeCell(plainText(of: $0)) }
            result.append(NSAttributedString(string: renderRow(cells) + "\n", attributes: attributes))
        }
        recordSegment(for: table, visibleStart: visibleStart)
    }

    private mutating func appendThematicBreak() {
        let visibleStart = result.length
        let attributes: [NSAttributedString.Key: Any] = [
            .font: bodyFont(),
            .foregroundColor: NSColor.tertiaryLabelColor,
            MarkdownRenderer.thematicBreakAttribute: true,
            .paragraphStyle: blockParagraphStyle(indent: 0),
        ]
        // A space carries the rule so the preview can stroke a line across it.
        result.append(NSAttributedString(string: " \n", attributes: attributes))
        _ = visibleStart
    }

    // MARK: - Inline elements

    private mutating func appendInline(
        children: MarkupChildren, baseFont: NSFont, indent: CGFloat, quoteDepth: Int
    ) {
        for child in children {
            appendInline(child, baseFont: baseFont, indent: indent, quoteDepth: quoteDepth)
        }
    }

    private mutating func appendInline(
        _ markup: Markup, baseFont: NSFont, indent: CGFloat, quoteDepth: Int
    ) {
        let paragraph = blockParagraphStyle(indent: indent)
        switch markup {
        case let text as Text:
            let visibleStart = result.length
            appendStyledText(text.string, font: baseFont, paragraph: paragraph, quoteDepth: quoteDepth)
            // Record the plain-text run so a selection of a word inside a styled
            // span maps to its exact source text (which excludes any surrounding
            // markers), enabling precise inline formatting and corruption-safe
            // edits. The Text node's range covers only the literal characters.
            recordSegment(for: text, visibleStart: visibleStart, kind: .text)
        case let emphasis as Emphasis:
            appendInline(
                children: emphasis.children, baseFont: italic(baseFont), indent: indent, quoteDepth: quoteDepth)
        case let strong as Strong:
            appendInline(children: strong.children, baseFont: bold(baseFont), indent: indent, quoteDepth: quoteDepth)
        case let strike as Strikethrough:
            let start = result.length
            appendInline(children: strike.children, baseFont: baseFont, indent: indent, quoteDepth: quoteDepth)
            let range = NSRange(location: start, length: result.length - start)
            if range.length > 0 {
                result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        case let code as InlineCode:
            var attributes = monospaceAttributes()
            attributes[.backgroundColor] = codeBackgroundColor()
            attributes[.paragraphStyle] = paragraph
            applyQuoteDepth(quoteDepth, to: &attributes)
            result.append(NSAttributedString(string: code.code, attributes: attributes))
        case let link as Link:
            appendLink(link, baseFont: baseFont, indent: indent, quoteDepth: quoteDepth)
        case let image as Image:
            let alt = image.plainText.isEmpty ? (image.title ?? "Bild") : image.plainText
            var attributes: [NSAttributedString.Key: Any] = [
                .font: italic(baseFont),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            applyQuoteDepth(quoteDepth, to: &attributes)
            result.append(NSAttributedString(string: "[Bild: \(alt)]", attributes: attributes))
        case let inlineHTML as InlineHTML:
            appendStyledText(inlineHTML.rawHTML, font: monospaceFont(), paragraph: paragraph, quoteDepth: quoteDepth)
        case is LineBreak:
            appendStyledText("\n", font: baseFont, paragraph: paragraph, quoteDepth: quoteDepth)
        case is SoftBreak:
            appendStyledText(" ", font: baseFont, paragraph: paragraph, quoteDepth: quoteDepth)
        case let container as InlineContainer:
            for child in container.children {
                appendInline(child, baseFont: baseFont, indent: indent, quoteDepth: quoteDepth)
            }
        default:
            break
        }
    }

    private mutating func appendLink(_ link: Link, baseFont: NSFont, indent: CGFloat, quoteDepth: Int) {
        let visibleStart = result.length
        appendInline(children: link.children, baseFont: baseFont, indent: indent, quoteDepth: quoteDepth)
        let range = NSRange(location: visibleStart, length: result.length - visibleStart)
        guard range.length > 0 else { return }
        result.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range)
        result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        if let destination = link.destination, let url = URL(string: destination) {
            result.addAttribute(.link, value: url, range: range)
        }
        recordSegment(for: link, visibleStart: visibleStart)
    }

    // MARK: - Low-level appends

    private mutating func appendStyledText(
        _ string: String, font: NSFont, paragraph: NSParagraphStyle, quoteDepth: Int
    ) {
        guard !string.isEmpty else { return }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        applyQuoteDepth(quoteDepth, to: &attributes)
        result.append(NSAttributedString(string: string, attributes: attributes))
    }

    private mutating func appendNewline(font: NSFont, indent: CGFloat, quoteDepth: Int) {
        appendStyledText("\n", font: font, paragraph: blockParagraphStyle(indent: indent), quoteDepth: quoteDepth)
    }

    private mutating func appendBlockSeparator(quoteDepth: Int = 0, indent: CGFloat = 0) {
        appendStyledText("\n", font: bodyFont(), paragraph: blockParagraphStyle(indent: indent), quoteDepth: quoteDepth)
    }

    private func applyQuoteDepth(_ depth: Int, to attributes: inout [NSAttributedString.Key: Any]) {
        guard depth > 0 else { return }
        attributes[MarkdownRenderer.blockquoteDepthAttribute] = depth
    }

    private mutating func recordSegment(
        for markup: Markup, visibleStart: Int, kind: SourceMap.Kind = .block
    ) {
        guard let range = markup.range else { return }
        let sourceStart = lineIndex.utf16Offset(for: range.lowerBound)
        let sourceEnd = lineIndex.utf16Offset(for: range.upperBound)
        guard sourceEnd >= sourceStart, result.length >= visibleStart else { return }
        segments.append(
            SourceMap.Segment(
                sourceRange: sourceStart..<sourceEnd,
                visibleRange: visibleStart..<result.length,
                kind: kind
            )
        )
    }

    private func plainText(of markup: Markup) -> String {
        if let cell = markup as? Markdown.Table.Cell {
            return cell.children.map { plainTextOfInline($0) }.joined()
        }
        return plainTextOfInline(markup)
    }

    private func plainTextOfInline(_ markup: Markup) -> String {
        if let text = markup as? Text { return text.string }
        if let code = markup as? InlineCode { return code.code }
        return markup.children.map { plainTextOfInline($0) }.joined()
    }

    // MARK: - Fonts and styles

    private func bodyFont() -> NSFont { NSFont.systemFont(ofSize: bodySize) }

    private func headingFont(level: Int) -> NSFont {
        let sizes: [Int: CGFloat] = [1: 24, 2: 20, 3: 17, 4: 15, 5: 14, 6: 13]
        let size = scaled(sizes[level] ?? 13)
        return NSFont.boldSystemFont(ofSize: size)
    }

    private func monospaceFont() -> NSFont {
        NSFont.monospacedSystemFont(ofSize: scaled(12.5), weight: .regular)
    }

    private func monospaceAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: monospaceFont(),
            .foregroundColor: NSColor.labelColor,
        ]
    }

    private func codeBackgroundColor() -> NSColor {
        NSColor.textBackgroundColor.blended(withFraction: 0.08, of: .labelColor) ?? NSColor.textBackgroundColor
    }

    private func blockParagraphStyle(indent: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.paragraphSpacing = 2
        return style
    }

    private func bold(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    }

    private func italic(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }
}
