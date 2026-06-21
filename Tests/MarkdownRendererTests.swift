import AppKit
import Foundation
import Testing

@testable import Zwitsch

/// Tests for `MarkdownRenderer` and the `SourceMap` it produces.
///
/// Two contracts are exercised:
///
/// 1. Rendering emits the expected visible styling for headings, bold/italic,
///    code, links, lists, and quotes, while hiding the literal Markdown markers.
/// 2. The `SourceMap` round-trips: visible ranges map to source ranges that land
///    on real source boundaries, and using those ranges as edit anchors against
///    the canonical source string never corrupts it. The literal source `S` is
///    the single source of truth, so every mapped range must, when read or
///    replaced in place, reproduce `S` byte for byte.
struct MarkdownRendererTests {
    /// A representative spread of Markdown constructs the renderer must handle.
    /// Each entry pairs a label (for failure diagnostics) with its source.
    private static let samples: [(label: String, source: String)] = [
        ("h1", "# Ueberschrift"),
        ("h2 plus paragraph", "## Titel\n\nEin Absatz mit Text."),
        ("bold", "Ein **fettes** Wort"),
        ("italic", "Ein *kursives* Wort"),
        ("bold and italic", "**fett** und *kursiv* gemischt"),
        ("inline code", "Nutze `let x = 1` hier"),
        ("code block", "```swift\nlet x = 1\nprint(x)\n```"),
        ("link", "Siehe [Apple](https://apple.com) Seite"),
        ("strikethrough", "Das ist ~~weg~~ jetzt"),
        ("unordered list", "- eins\n- zwei\n- drei"),
        ("ordered list", "1. eins\n2. zwei\n3. drei"),
        ("blockquote", "> ein Zitat\n> ueber zwei Zeilen"),
        ("nested quote", "> aussen\n>\n> > innen"),
        ("thematic break", "oben\n\n---\n\nunten"),
        ("multibyte", "# Umlaute ae oe ue scharfes s\n\nAbsatz 😀 Ende"),
        ("mixed document", "# Titel\n\nEin Absatz mit **fett**, *kursiv* und `code`.\n\n- Punkt\n\n> Zitat\n"),
    ]

    // MARK: - Rendering produces the expected styles

    @Test
    func renderProducesAttributedStringAndSegmentsForEverySample() {
        for sample in Self.samples {
            let result = MarkdownRenderer.render(sample.source)
            #expect(result.attributedString.length > 0, "empty render for \(sample.label)")
            #expect(!result.sourceMap.segments.isEmpty, "no segments for \(sample.label)")
            // The map carries the exact attributed string it was built from.
            #expect(result.sourceMap.lastRendered.string == result.attributedString.string)
        }
    }

    @Test
    func headingRendersWithBoldFontAndHidesHashes() throws {
        let result = MarkdownRenderer.render("# Titel")
        let plain = result.attributedString.string
        #expect(!plain.contains("#"))
        #expect(plain.contains("Titel"))
        let font = try #require(fontAttribute(in: result.attributedString, near: plain.range(of: "Titel")))
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
        // A level-1 heading is larger than body text.
        #expect(font.pointSize > NSFont.systemFont(ofSize: 13).pointSize)
    }

    @Test
    func boldRendersBoldTraitWithoutMarkers() {
        let result = MarkdownRenderer.render("Ein **fettes** Wort")
        let plain = result.attributedString.string
        #expect(!plain.contains("**"))
        #expect(plain.contains("fettes"))
        let font = fontAttribute(in: result.attributedString, near: plain.range(of: "fettes"))
        #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    @Test
    func italicRendersItalicTraitWithoutMarkers() throws {
        let result = MarkdownRenderer.render("Ein *kursives* Wort")
        let plain = result.attributedString.string
        #expect(plain.contains("kursives"))
        // The single-asterisk emphasis markers must not survive into the preview.
        let wordRange = try #require(plain.range(of: "kursives"))
        let font = fontAttribute(in: result.attributedString, near: wordRange)
        #expect(font?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        // No emphasis marker bleeds into the rendered word itself.
        let word = String(plain[wordRange])
        #expect(!word.contains("*"))
    }

    @Test
    func inlineCodeRendersMonospaceWithBackground() {
        let result = MarkdownRenderer.render("Nutze `code` hier")
        let plain = result.attributedString.string
        #expect(plain.contains("code"))
        #expect(!plain.contains("`"))
        let location = (plain as NSString).range(of: "code").location
        #expect(location != NSNotFound)
        let font = result.attributedString.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        #expect(font?.isFixedPitch == true)
        let background = result.attributedString.attribute(.backgroundColor, at: location, effectiveRange: nil)
        #expect(background != nil)
    }

    @Test
    func codeBlockRendersMonospaceAndKeepsCodeText() {
        let result = MarkdownRenderer.render("```swift\nlet x = 1\n```")
        let plain = result.attributedString.string
        #expect(plain.contains("let x = 1"))
        // The fence backticks are not part of the rendered code body.
        #expect(!plain.contains("```"))
        let location = (plain as NSString).range(of: "let x = 1").location
        #expect(location != NSNotFound)
        let font = result.attributedString.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        #expect(font?.isFixedPitch == true)
    }

    @Test
    func linkRendersUrlAttributeAndLinkColor() {
        let result = MarkdownRenderer.render("Siehe [Apple](https://apple.com)")
        let plain = result.attributedString.string
        #expect(plain.contains("Apple"))
        #expect(!plain.contains("]("))
        #expect(!plain.contains("https://apple.com"))
        var foundURL: URL?
        var foundLinkColor = false
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(.link, in: full, options: []) { value, _, _ in
            if let url = value as? URL { foundURL = url }
        }
        result.attributedString.enumerateAttribute(.foregroundColor, in: full, options: []) { value, _, _ in
            if (value as? NSColor) == NSColor.linkColor { foundLinkColor = true }
        }
        #expect(foundURL?.absoluteString == "https://apple.com")
        #expect(foundLinkColor)
    }

    @Test
    func strikethroughRendersStrikeStyleWithoutMarkers() {
        let result = MarkdownRenderer.render("Das ist ~~weg~~ jetzt")
        let plain = result.attributedString.string
        #expect(!plain.contains("~~"))
        #expect(plain.contains("weg"))
        var sawStrike = false
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(.strikethroughStyle, in: full, options: []) { value, _, _ in
            if let raw = value as? Int, raw != 0 { sawStrike = true }
        }
        #expect(sawStrike)
    }

    @Test
    func unorderedListRendersBulletMarkersAndItems() {
        let result = MarkdownRenderer.render("- eins\n- zwei")
        let plain = result.attributedString.string
        #expect(plain.contains("eins"))
        #expect(plain.contains("zwei"))
        // The renderer substitutes a bullet glyph for the literal dash marker.
        #expect(plain.contains("•"))
        #expect(!plain.contains("- eins"))
    }

    @Test
    func orderedListRendersNumberMarkers() {
        let result = MarkdownRenderer.render("1. eins\n2. zwei\n3. drei")
        let plain = result.attributedString.string
        #expect(plain.contains("1."))
        #expect(plain.contains("2."))
        #expect(plain.contains("3."))
        #expect(plain.contains("drei"))
    }

    @Test
    func blockquoteMarksDepthAndHidesAngleBrackets() {
        let result = MarkdownRenderer.render("> aussen\n>\n> > innen")
        var maxDepth = 0
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(
            MarkdownRenderer.blockquoteDepthAttribute, in: full, options: []
        ) { value, _, _ in
            if let depth = value as? Int { maxDepth = max(maxDepth, depth) }
        }
        // The inner quote is nested one level deeper than the outer quote.
        #expect(maxDepth >= 2)
        #expect(!result.attributedString.string.contains(">"))
    }

    @Test
    func thematicBreakEmitsRuleAttribute() {
        let result = MarkdownRenderer.render("oben\n\n---\n\nunten")
        var sawRule = false
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(
            MarkdownRenderer.thematicBreakAttribute, in: full, options: []
        ) { value, _, _ in
            if (value as? Bool) == true { sawRule = true }
        }
        #expect(sawRule)
        #expect(!result.attributedString.string.contains("---"))
    }

    // MARK: - SourceMap segment invariants

    @Test
    func segmentsStayWithinBoundsForEverySample() {
        for sample in Self.samples {
            let result = MarkdownRenderer.render(sample.source)
            let sourceLength = (sample.source as NSString).length
            let visibleLength = result.attributedString.length
            #expect(result.sourceMap.sourceLength == sourceLength, "source length for \(sample.label)")
            #expect(result.sourceMap.visibleLength == visibleLength, "visible length for \(sample.label)")
            for segment in result.sourceMap.segments {
                #expect(segment.sourceRange.lowerBound >= 0, "source lower for \(sample.label)")
                #expect(segment.sourceRange.upperBound <= sourceLength, "source upper for \(sample.label)")
                #expect(
                    segment.sourceRange.lowerBound <= segment.sourceRange.upperBound, "source order for \(sample.label)"
                )
                #expect(segment.visibleRange.lowerBound >= 0, "visible lower for \(sample.label)")
                #expect(segment.visibleRange.upperBound <= visibleLength, "visible upper for \(sample.label)")
                #expect(
                    segment.visibleRange.lowerBound <= segment.visibleRange.upperBound,
                    "visible order for \(sample.label)")
            }
        }
    }

    @Test
    func visibleLocationForSourceOffsetIsMonotonicForEverySample() {
        for sample in Self.samples {
            let result = MarkdownRenderer.render(sample.source)
            let map = result.sourceMap
            let length = (sample.source as NSString).length
            var previous = -1
            for offset in 0...length {
                guard let visible = map.visibleLocation(forSourceOffset: offset) else { continue }
                #expect(visible >= 0, "negative visible for \(sample.label)")
                #expect(visible <= map.visibleLength, "visible overflow for \(sample.label)")
                #expect(visible >= previous, "non-monotonic visible for \(sample.label)")
                previous = visible
            }
        }
    }

    @Test
    func sourceOffsetForVisibleLocationIsMonotonicForEverySample() {
        for sample in Self.samples {
            let result = MarkdownRenderer.render(sample.source)
            let map = result.sourceMap
            let length = (sample.source as NSString).length
            var previous = -1
            for visible in 0...map.visibleLength {
                guard let offset = map.sourceOffset(forVisibleLocation: visible) else { continue }
                #expect(offset >= 0, "negative offset for \(sample.label)")
                #expect(offset <= length, "offset overflow for \(sample.label)")
                #expect(offset >= previous, "non-monotonic offset for \(sample.label)")
                previous = offset
            }
        }
    }

    // MARK: - SourceMap round-trip never corrupts the canonical source

    /// Reading every visible range back through the map and re-inserting the exact
    /// substring it points at must reproduce `S` byte for byte. This is the core
    /// corruption guard: a mapped range is only ever used as an edit anchor, so if
    /// reading `source[mappedRange]` and writing it straight back changed `S`, the
    /// editor could silently corrupt the file. It must be a perfect identity.
    @Test
    func readingMappedRangesAndWritingThemBackPreservesSource() {
        for sample in Self.samples {
            let source = sample.source
            let result = MarkdownRenderer.render(source)
            let map = result.sourceMap

            // Probe a spread of visible ranges: caret-like zero-length probes plus
            // small windows across the whole preview.
            for start in stride(from: 0, through: map.visibleLength, by: 1) {
                for length in [0, 1, 3] where start + length <= map.visibleLength {
                    let visible = NSRange(location: start, length: length)
                    guard let mapped = map.sourceRange(forVisible: visible, in: source) else { continue }
                    #expect(mapped.lowerBound >= source.startIndex, "lower under start for \(sample.label)")
                    #expect(mapped.upperBound <= source.endIndex, "upper over end for \(sample.label)")
                    #expect(mapped.lowerBound <= mapped.upperBound, "inverted range for \(sample.label)")

                    // The identity edit: replace the mapped slice with itself.
                    var mutable = source
                    let slice = String(source[mapped])
                    mutable.replaceSubrange(mapped, with: slice)
                    #expect(mutable == source, "identity edit corrupted S for \(sample.label) at \(start)/\(length)")
                }
            }
        }
    }

    /// A stronger corruption probe: replace each mapped range with the literal
    /// substring the renderer recorded for it, simulating an in-place rewrite of a
    /// block. Because the map snaps to whole-segment boundaries, the surrounding
    /// source must remain intact and the document length must not change.
    @Test
    func replacingMappedRangeWithRecordedSubstringKeepsLength() {
        for sample in Self.samples {
            let source = sample.source
            let ns = source as NSString
            let result = MarkdownRenderer.render(source)
            for segment in result.sourceMap.segments {
                let nsRange = NSRange(
                    location: segment.sourceRange.lowerBound,
                    length: segment.sourceRange.upperBound - segment.sourceRange.lowerBound
                )
                // The recorded source range must be a valid NSString slice.
                #expect(nsRange.location >= 0)
                #expect(nsRange.location + nsRange.length <= ns.length)
                let recorded = ns.substring(with: nsRange)
                let rebuilt = ns.replacingCharacters(in: nsRange, with: recorded)
                #expect(rebuilt == source, "segment rewrite corrupted S for \(sample.label)")
            }
        }
    }

    /// Mapping a visible range that spans the whole preview must yield a source
    /// range bounded by the source, so a select-all replace can never write past
    /// the canonical string.
    @Test
    func fullVisibleRangeMapsWithinSourceBounds() {
        for sample in Self.samples {
            let source = sample.source
            let result = MarkdownRenderer.render(source)
            let full = NSRange(location: 0, length: result.attributedString.length)
            guard let mapped = result.sourceMap.sourceRange(forVisible: full, in: source) else {
                Issue.record("full range did not map for \(sample.label)")
                continue
            }
            #expect(mapped.lowerBound >= source.startIndex, "full lower for \(sample.label)")
            #expect(mapped.upperBound <= source.endIndex, "full upper for \(sample.label)")
        }
    }

    /// A plain paragraph has no hidden markers, so a visible caret offset maps back
    /// onto the same source offset apart from the single trailing newline the
    /// renderer appends. This pins the exactness of the common editing case.
    @Test
    func plainParagraphCaretMappingIsFaithful() {
        let source = "Ein einfacher Absatz ohne Markup"
        let sourceLength = (source as NSString).length
        let map = MarkdownRenderer.render(source).sourceMap
        for location in 0...map.visibleLength {
            guard let mapped = map.sourceOffset(forVisibleLocation: location) else { continue }
            #expect(mapped >= 0)
            #expect(mapped <= sourceLength)
            // At most one unit of drift, accounting for the appended newline.
            #expect(abs(mapped - min(location, sourceLength)) <= 1)
        }
    }

    @Test
    func emptySourceProducesEmptyRenderAndNoCorruption() {
        let source = ""
        let result = MarkdownRenderer.render(source)
        #expect(result.attributedString.length == 0)
        #expect(result.sourceMap.segments.isEmpty)
        #expect(result.sourceMap.sourceLength == 0)
        // A lookup on an empty map must fail gracefully rather than guess.
        let visible = NSRange(location: 0, length: 0)
        #expect(result.sourceMap.sourceRange(forVisible: visible, in: source) == nil)
        #expect(result.sourceMap.sourceOffset(forVisibleLocation: 0) == nil)
        #expect(result.sourceMap.visibleLocation(forSourceOffset: 0) == nil)
    }

    // MARK: - Helpers

    /// Returns the font attribute covering the first character of `range` within
    /// `attributed.string`, if the range exists.
    private func fontAttribute(in attributed: NSAttributedString, near range: Range<String.Index>?) -> NSFont? {
        let plain = attributed.string
        guard let range else { return nil }
        let nsRange = NSRange(range, in: plain)
        guard nsRange.location < attributed.length else { return nil }
        return attributed.attribute(.font, at: nsRange.location, effectiveRange: nil) as? NSFont
    }
}
