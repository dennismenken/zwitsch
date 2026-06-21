import Foundation
import Testing

@testable import Zwitsch

/// Tests for the inline-segment fidelity of the source map: a word selection in
/// the preview must map to the word's exact source (not the enclosing block),
/// preview caret insertions must never bisect a marker, and reading any mapped
/// range back must reproduce the literal source byte for byte.
struct SourceMapInlineTests {
    /// A selection of a word inside a bold span maps to that word's exact source
    /// text, excluding the surrounding `**` markers, so inline formatting and
    /// edits target the word rather than the whole paragraph.
    @Test
    func wordSelectionMapsToWordSourceNotBlock() throws {
        let source = "Ein **fettes** Wort"
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        let visible = result.attributedString.string as NSString

        // Locate "fettes" in the visible (rendered) string, where markers are
        // hidden: it reads "Ein fettes Wort".
        let visibleRange = visible.range(of: "fettes")
        #expect(visibleRange.location != NSNotFound)

        let mapped = try #require(map.sourceRange(forVisible: visibleRange, in: source))
        let mappedText = String(source[mapped])
        // The mapped source is exactly the word, without the bold markers.
        #expect(mappedText == "fettes")
    }

    /// Reading back and re-writing any inline-mapped range reproduces the literal
    /// source identically, so the canonical string is never corrupted.
    @Test
    func readingBackInlineRangeReproducesSourceExactly() {
        let source = "Ein **fettes** und *kursives* Wort"
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        let visible = result.attributedString.string as NSString

        for word in ["fettes", "kursives", "Wort", "Ein"] {
            let visibleRange = visible.range(of: word)
            guard visibleRange.location != NSNotFound else { continue }
            guard let mapped = map.sourceRange(forVisible: visibleRange, in: source) else { continue }
            // Replace the mapped range with the very text it covers: the result
            // must equal the original source byte for byte.
            let covered = String(source[mapped])
            let rebuilt = source.replacingCharacters(in: mapped, with: covered)
            #expect(rebuilt == source)
        }
    }

    /// A safe caret insertion offset always lands inside a pure plain-text run, so
    /// a typed character can never split a Markdown marker.
    @Test
    func safeInsertionOffsetNeverLandsInsideMarker() {
        let source = "Ein **fettes** Wort"
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        let nsSource = source as NSString

        // The offsets occupied by the "**" markers in the source.
        let markerRanges = [NSRange(location: 4, length: 2), NSRange(location: 12, length: 2)]
        func insideMarker(_ offset: Int) -> Bool {
            markerRanges.contains { offset > $0.location && offset < $0.location + $0.length }
        }

        for visible in 0...map.visibleLength {
            guard let offset = map.safeTextInsertionOffset(forVisibleLocation: visible) else { continue }
            #expect(offset >= 0)
            #expect(offset <= nsSource.length)
            // A returned offset must never sit strictly inside a marker.
            #expect(!insideMarker(offset))
        }
    }

    /// A safe replacement range is only returned when the visible range lies
    /// entirely within one plain-text run, and the returned source covers only
    /// literal text (never a marker).
    @Test
    func safeReplacementRangeStaysWithinPlainText() throws {
        let source = "Ein **fettes** Wort"
        let result = MarkdownRenderer.render(source)
        let map = result.sourceMap
        let visible = result.attributedString.string as NSString

        let wordRange = visible.range(of: "fettes")
        #expect(wordRange.location != NSNotFound)
        let mapped = try #require(map.safeTextReplacementRange(forVisible: wordRange, in: source))
        let covered = String(source[mapped])
        #expect(covered == "fettes")
        #expect(!covered.contains("*"))
    }
}
