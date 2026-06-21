import Foundation
import Testing

@testable import Zwitsch

/// Tests for the editor's pure transforms and rendering contracts.
struct EditorTests {
    @Test
    func boldWrapsSelection() {
        let source = "Hallo Welt"
        let range = NSRange(location: 6, length: 4)  // "Welt"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo **Welt**")
        let selected = (result.source as NSString).substring(with: result.selectedRange)
        #expect(selected == "Welt")
    }

    @Test
    func italicWrapsEmptySelectionAndPlacesCaret() {
        let source = "ab"
        let range = NSRange(location: 1, length: 0)
        let result = MarkdownCommands.italic(source: source, range: range)
        #expect(result.source == "a**b")
        #expect(result.selectedRange.location == 2)
        #expect(result.selectedRange.length == 0)
    }

    @Test
    func headingPrefixesEachSelectedLine() {
        let source = "Zeile eins\nZeile zwei"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 2)
        #expect(result.source == "## Zeile eins\n## Zeile zwei")
    }

    @Test
    func unorderedListPrefixesLines() {
        let source = "a\nb"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.unorderedList(source: source, range: range)
        #expect(result.source == "- a\n- b")
    }

    @Test
    func orderedListNumbersLines() {
        let source = "a\nb\nc"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.orderedList(source: source, range: range)
        #expect(result.source == "1. a\n2. b\n3. c")
    }

    @Test
    func linkUsesSelectionAsLabel() {
        let source = "siehe Apple"
        let range = NSRange(location: 6, length: 5)  // "Apple"
        let result = MarkdownCommands.link(source: source, range: range, url: "https://apple.com")
        #expect(result.source == "siehe [Apple](https://apple.com)")
        let selected = (result.source as NSString).substring(with: result.selectedRange)
        #expect(selected == "Apple")
    }

    @Test
    func rendererProducesNonEmptyOutputForHeadings() {
        let source = "# Titel\n\nEin Absatz mit **fett** und *kursiv*."
        let result = MarkdownRenderer.render(source)
        #expect(result.attributedString.length > 0)
        #expect(!result.sourceMap.segments.isEmpty)
    }

    @Test
    func sourceMapMapsOffsetToVisibleLocationMonotonically() {
        let source = "# Titel\n\nAbsatz"
        let result = MarkdownRenderer.render(source)
        let early = result.sourceMap.visibleLocation(forSourceOffset: 0)
        let late = result.sourceMap.visibleLocation(forSourceOffset: (source as NSString).length)
        #expect(early != nil)
        #expect(late != nil)
        if let early, let late {
            #expect(early <= late)
        }
    }

    @Test
    func diffDetectsInsertionAndRemoval() {
        let old = "a\nb\nc"
        let new = "a\nx\nc"
        let lines = DiffView.computeDiff(old: old, new: new)
        #expect(lines.contains { $0.kind == .removed && $0.text == "b" })
        #expect(lines.contains { $0.kind == .inserted && $0.text == "x" })
        #expect(lines.contains { $0.kind == .context && $0.text == "a" })
    }

    // MARK: - Inline toggling

    @Test
    func boldTogglesOffWhenMarkersSurroundSelection() {
        // Selection covers exactly the inner text of "**Welt**".
        let source = "Hallo **Welt**"
        let range = NSRange(location: 8, length: 4)  // "Welt"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo Welt")
        let selected = (result.source as NSString).substring(with: result.selectedRange)
        #expect(selected == "Welt")
    }

    @Test
    func boldTogglesOffWhenSelectionIncludesMarkers() {
        // Selection covers the whole "**Welt**" including its markers.
        let source = "Hallo **Welt**"
        let range = NSRange(location: 6, length: 8)  // "**Welt**"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo Welt")
    }

    @Test
    func boldRoundTripsToIdentity() {
        let source = "Ein Wort"
        let range = NSRange(location: 4, length: 4)  // "Wort"
        let on = MarkdownCommands.bold(source: source, range: range)
        let off = MarkdownCommands.bold(source: on.source, range: on.selectedRange)
        #expect(off.source == source)
    }

    @Test
    func strikethroughTogglesAround() {
        let source = "alt"
        let range = NSRange(location: 0, length: 3)
        let on = MarkdownCommands.strikethrough(source: source, range: range)
        #expect(on.source == "~~alt~~")
        let off = MarkdownCommands.strikethrough(source: on.source, range: on.selectedRange)
        #expect(off.source == "alt")
    }

    @Test
    func inlineCodeTogglesAround() {
        let source = "let x = 1"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.inlineCode(source: source, range: range)
        #expect(on.source == "`let x = 1`")
        let off = MarkdownCommands.inlineCode(source: on.source, range: on.selectedRange)
        #expect(off.source == "let x = 1")
    }

    // MARK: - Line toggling

    @Test
    func headingTogglesOffWhenAlreadyAtLevel() {
        let source = "## Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 2)
        #expect(result.source == "Titel")
    }

    @Test
    func headingReplacesExistingLevel() {
        let source = "# Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 3)
        #expect(result.source == "### Titel")
    }

    @Test
    func blockquoteTogglesPrefix() {
        let source = "Zeile eins\nZeile zwei"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.blockquote(source: source, range: range)
        #expect(on.source == "> Zeile eins\n> Zeile zwei")
        let off = MarkdownCommands.blockquote(source: on.source, range: on.selectedRange)
        #expect(off.source == "Zeile eins\nZeile zwei")
    }

    @Test
    func unorderedListTogglesOff() {
        let source = "- a\n- b"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.unorderedList(source: source, range: range)
        #expect(result.source == "a\nb")
    }

    @Test
    func orderedListTogglesOff() {
        let source = "1. a\n2. b\n3. c"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.orderedList(source: source, range: range)
        #expect(result.source == "a\nb\nc")
    }

    @Test
    func headingPreservesTrailingNewline() {
        let source = "Titel\n"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 1)
        #expect(result.source == "# Titel\n")
    }

    @Test
    func commandsAreRobustAgainstNotFoundSelection() {
        let source = "Text"
        let range = NSRange(location: NSNotFound, length: 0)
        let result = MarkdownCommands.bold(source: source, range: range)
        // The marker is appended at the end without crashing or corrupting text.
        #expect(result.source.hasPrefix("Text"))
    }

    // MARK: - Renderer coverage

    @Test
    func rendererHidesInlineMarkers() {
        let source = "Ein **fettes** Wort"
        let rendered = MarkdownRenderer.render(source).attributedString.string
        #expect(!rendered.contains("**"))
        #expect(rendered.contains("fettes"))
    }

    @Test
    func rendererRendersStrikethroughWithoutMarkers() {
        let source = "~~weg~~"
        let result = MarkdownRenderer.render(source)
        let plain = result.attributedString.string
        #expect(!plain.contains("~~"))
        #expect(plain.contains("weg"))
        var sawStrike = false
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(.strikethroughStyle, in: full, options: []) { value, _, _ in
            if value != nil { sawStrike = true }
        }
        #expect(sawStrike)
    }

    @Test
    func rendererMarksBlockquoteDepth() {
        let source = "> zitiert"
        let result = MarkdownRenderer.render(source)
        var depth = 0
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(
            MarkdownRenderer.blockquoteDepthAttribute, in: full, options: []
        ) { value, _, _ in
            if let level = value as? Int { depth = max(depth, level) }
        }
        #expect(depth >= 1)
        #expect(!result.attributedString.string.contains(">"))
    }

    @Test
    func rendererRendersLinkWithURL() {
        let source = "[Apple](https://apple.com)"
        let result = MarkdownRenderer.render(source)
        var foundURL: URL?
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(.link, in: full, options: []) { value, _, _ in
            if let url = value as? URL { foundURL = url }
        }
        #expect(foundURL?.absoluteString == "https://apple.com")
        #expect(result.attributedString.string.contains("Apple"))
        #expect(!result.attributedString.string.contains("]("))
    }

    @Test
    func rendererRendersImageAsAltMarker() {
        let source = "![Logo](logo.png)"
        let plain = MarkdownRenderer.render(source).attributedString.string
        #expect(plain.contains("Logo"))
        #expect(!plain.contains("logo.png"))
    }

    @Test
    func rendererEmitsThematicBreakAttribute() {
        let source = "oben\n\n---\n\nunten"
        let result = MarkdownRenderer.render(source)
        var sawRule = false
        let full = NSRange(location: 0, length: result.attributedString.length)
        result.attributedString.enumerateAttribute(
            MarkdownRenderer.thematicBreakAttribute, in: full, options: []
        ) { value, _, _ in
            if (value as? Bool) == true { sawRule = true }
        }
        #expect(sawRule)
    }

    // MARK: - SourceMap safety

    @Test
    func sourceMapVisibleRangeMapsToSafeSourceRange() {
        let source = "# Titel\n\nEin Absatz mit **fett**."
        let result = MarkdownRenderer.render(source)
        let attributedLength = result.attributedString.length
        // Map the entire preview back: must land on real source boundaries and
        // never exceed the source, so applying it can never corrupt S.
        let full = NSRange(location: 0, length: attributedLength)
        let mapped = result.sourceMap.sourceRange(forVisible: full, in: source)
        #expect(mapped != nil)
        if let mapped {
            #expect(mapped.lowerBound >= source.startIndex)
            #expect(mapped.upperBound <= source.endIndex)
        }
    }

    @Test
    func sourceMapVisibleRangeNeverExceedsSourceForMultibyte() {
        // Includes umlauts and an emoji to stress UTF-8/UTF-16 offset math.
        let source = "# Ueberschrift mit Umlaut ae oe ue\n\nAbsatz 😀 Ende"
        let result = MarkdownRenderer.render(source)
        for segment in result.sourceMap.segments {
            #expect(segment.sourceRange.lowerBound >= 0)
            #expect(segment.sourceRange.upperBound <= (source as NSString).length)
            #expect(segment.sourceRange.lowerBound <= segment.sourceRange.upperBound)
        }
    }

    @Test
    func sourceMapMonotonicAcrossDocument() {
        let source = "# A\n\nB\n\n## C\n\nD"
        let result = MarkdownRenderer.render(source)
        let ns = source as NSString
        var previous = -1
        for offset in stride(from: 0, through: ns.length, by: 1) {
            if let visible = result.sourceMap.visibleLocation(forSourceOffset: offset) {
                #expect(visible >= previous)
                previous = visible
            }
        }
    }

    // MARK: - Visible-to-source caret mapping

    @Test
    func sourceOffsetForVisibleLocationStaysWithinSource() {
        let source = "# Titel\n\nEin Absatz mit **fett** und Text."
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        let sourceLength = (source as NSString).length
        for visible in stride(from: 0, through: map.visibleLength, by: 1) {
            if let offset = map.sourceOffset(forVisibleLocation: visible) {
                #expect(offset >= 0)
                #expect(offset <= sourceLength)
            }
        }
    }

    @Test
    func sourceOffsetMapsPlainParagraphFaithfully() {
        // A single plain paragraph renders with its characters in order plus a
        // trailing newline that has no source counterpart. The visible caret
        // offset must therefore map back exactly through the body of the text and
        // never drift by more than that one appended newline, always staying
        // within the source so an insertion there can never corrupt S.
        let source = "Ein einfacher Absatz"
        let sourceLength = (source as NSString).length
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        for location in 0...map.visibleLength {
            guard let mapped = map.sourceOffset(forVisibleLocation: location) else { continue }
            #expect(mapped >= 0)
            #expect(mapped <= sourceLength)
            // Within the rendered body (before the trailing newline) the mapping
            // is exact; the appended newline accounts for at most one unit of
            // approximation at the very end.
            #expect(abs(mapped - min(location, sourceLength)) <= 1)
        }
    }

    @Test
    func sourceOffsetIsMonotonicAcrossVisibleRange() {
        let source = "# A\n\nEin Absatz\n\n## B\n\nNoch einer"
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        var previous = -1
        for visible in stride(from: 0, through: map.visibleLength, by: 1) {
            if let offset = map.sourceOffset(forVisibleLocation: visible) {
                #expect(offset >= previous)
                previous = offset
            }
        }
    }
}
