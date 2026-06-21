import Foundation
import Testing

@testable import Zwitsch

/// Focused suite for `MarkdownCommands`, the pure string transforms behind the
/// bubble toolbar.
///
/// Every command takes the literal source string plus an `NSRange` and returns a
/// rewritten source together with the range to restore. These tests exercise the
/// public surface only and verify three properties throughout:
/// applying a command adds the expected markup, applying it a second time on the
/// returned selection removes it again (idempotent toggling), and the canonical
/// source is never corrupted for empty or boundary selections.
///
/// The helper below restores the convention used elsewhere: it substrings the
/// returned source with the returned range so tests can assert on what the user
/// would see selected after the command, not just on the raw string.
struct MarkdownCommandsTests {
    /// Substring of `result.source` covered by `result.selectedRange`.
    private func selectedText(_ result: MarkdownCommands.Result) -> String {
        (result.source as NSString).substring(with: result.selectedRange)
    }

    // MARK: - Bold (strong)

    @Test
    func boldWrapsSelectionAndKeepsItSelected() {
        let source = "Hallo Welt"
        let range = NSRange(location: 6, length: 4)  // "Welt"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo **Welt**")
        #expect(selectedText(result) == "Welt")
    }

    @Test
    func boldTogglesOffWhenMarkersSurroundTheSelection() {
        // Selection covers exactly the inner text inside the markers.
        let source = "Hallo **Welt**"
        let range = NSRange(location: 8, length: 4)  // "Welt"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo Welt")
        #expect(selectedText(result) == "Welt")
    }

    @Test
    func boldTogglesOffWhenSelectionIncludesItsMarkers() {
        // Selection covers the whole "**Welt**" including the markers.
        let source = "Hallo **Welt**"
        let range = NSRange(location: 6, length: 8)  // "**Welt**"
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "Hallo Welt")
        #expect(selectedText(result) == "Welt")
    }

    @Test
    func boldRoundTripsToIdentity() {
        let source = "Ein Wort"
        let range = NSRange(location: 4, length: 4)  // "Wort"
        let on = MarkdownCommands.bold(source: source, range: range)
        let off = MarkdownCommands.bold(source: on.source, range: on.selectedRange)
        #expect(off.source == source)
        #expect(selectedText(off) == "Wort")
    }

    // MARK: - Italic (emphasis)

    @Test
    func italicWrapsSelectionWithSingleAsterisks() {
        let source = "ganz wichtig"
        let range = NSRange(location: 5, length: 7)  // "wichtig"
        let on = MarkdownCommands.italic(source: source, range: range)
        #expect(on.source == "ganz *wichtig*")
        #expect(selectedText(on) == "wichtig")
        let off = MarkdownCommands.italic(source: on.source, range: on.selectedRange)
        #expect(off.source == source)
    }

    @Test
    func italicTogglesOffWhenSelectionIncludesItsMarkers() {
        let source = "*x*"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.italic(source: source, range: range)
        #expect(result.source == "x")
        #expect(selectedText(result) == "x")
    }

    // MARK: - Strikethrough

    @Test
    func strikethroughWrapsAndTogglesBack() {
        let source = "alt"
        let range = NSRange(location: 0, length: 3)
        let on = MarkdownCommands.strikethrough(source: source, range: range)
        #expect(on.source == "~~alt~~")
        #expect(selectedText(on) == "alt")
        let off = MarkdownCommands.strikethrough(source: on.source, range: on.selectedRange)
        #expect(off.source == "alt")
        #expect(selectedText(off) == "alt")
    }

    @Test
    func strikethroughTogglesOffWhenMarkersSurroundTheSelection() {
        let source = "Wort ~~weg~~ hier"
        let range = NSRange(location: 7, length: 3)  // "weg" inside the markers
        let result = MarkdownCommands.strikethrough(source: source, range: range)
        #expect(result.source == "Wort weg hier")
        #expect(selectedText(result) == "weg")
    }

    // MARK: - Inline code

    @Test
    func inlineCodeWrapsAndTogglesBack() {
        let source = "let x = 1"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.inlineCode(source: source, range: range)
        #expect(on.source == "`let x = 1`")
        #expect(selectedText(on) == "let x = 1")
        let off = MarkdownCommands.inlineCode(source: on.source, range: on.selectedRange)
        #expect(off.source == "let x = 1")
    }

    @Test
    func inlineCodeTogglesOffWhenBacktickSurroundsTheSelection() {
        let source = "siehe `foo` an"
        let range = NSRange(location: 7, length: 3)  // "foo"
        let result = MarkdownCommands.inlineCode(source: source, range: range)
        #expect(result.source == "siehe foo an")
        #expect(selectedText(result) == "foo")
    }

    // MARK: - Headings

    @Test
    func headingPrefixesEachSelectedLine() {
        let source = "Zeile eins\nZeile zwei"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 2)
        #expect(result.source == "## Zeile eins\n## Zeile zwei")
    }

    @Test
    func headingTogglesOffWhenAlreadyAtRequestedLevel() {
        let source = "## Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 2)
        #expect(result.source == "Titel")
    }

    @Test
    func headingReplacesExistingLevelWithRequestedLevel() {
        let source = "# Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 3)
        #expect(result.source == "### Titel")
    }

    @Test
    func headingClampsLevelIntoOneThroughSix() {
        let source = "Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let tooHigh = MarkdownCommands.heading(source: source, range: range, level: 9)
        #expect(tooHigh.source == "###### Titel")
        let tooLow = MarkdownCommands.heading(source: source, range: range, level: 0)
        #expect(tooLow.source == "# Titel")
    }

    @Test
    func headingRoundTripsAtSameLevel() {
        let source = "Titel"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.heading(source: source, range: range, level: 1)
        #expect(on.source == "# Titel")
        let off = MarkdownCommands.heading(source: on.source, range: on.selectedRange, level: 1)
        #expect(off.source == "Titel")
    }

    @Test
    func headingPreservesTrailingNewline() {
        let source = "Titel\n"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.heading(source: source, range: range, level: 1)
        #expect(result.source == "# Titel\n")
    }

    // MARK: - Blockquote

    @Test
    func blockquoteTogglesPrefixOnAndOff() {
        let source = "Zeile eins\nZeile zwei"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.blockquote(source: source, range: range)
        #expect(on.source == "> Zeile eins\n> Zeile zwei")
        let off = MarkdownCommands.blockquote(source: on.source, range: on.selectedRange)
        #expect(off.source == "Zeile eins\nZeile zwei")
    }

    @Test
    func blockquoteIsIdempotentToggling() {
        let source = "Zitat"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let once = MarkdownCommands.blockquote(source: source, range: range)
        let twice = MarkdownCommands.blockquote(source: once.source, range: once.selectedRange)
        let thrice = MarkdownCommands.blockquote(source: twice.source, range: twice.selectedRange)
        #expect(once.source == "> Zitat")
        #expect(twice.source == "Zitat")
        #expect(thrice.source == "> Zitat")
    }

    // MARK: - Unordered list

    @Test
    func unorderedListPrefixesEachLine() {
        let source = "a\nb"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.unorderedList(source: source, range: range)
        #expect(result.source == "- a\n- b")
    }

    @Test
    func unorderedListTogglesOffWhenAllLinesAreItems() {
        let source = "- a\n- b"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownCommands.unorderedList(source: source, range: range)
        #expect(result.source == "a\nb")
    }

    @Test
    func unorderedListRoundTrips() {
        let source = "eins\nzwei"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let on = MarkdownCommands.unorderedList(source: source, range: range)
        let off = MarkdownCommands.unorderedList(source: on.source, range: on.selectedRange)
        #expect(off.source == source)
    }

    // MARK: - Link insertion

    @Test
    func linkUsesSelectionAsLabel() {
        let source = "siehe Apple"
        let range = NSRange(location: 6, length: 5)  // "Apple"
        let result = MarkdownCommands.link(source: source, range: range, url: "https://apple.com")
        #expect(result.source == "siehe [Apple](https://apple.com)")
        #expect(selectedText(result) == "Apple")
    }

    @Test
    func linkInsertsPlaceholderLabelForEmptySelection() {
        let source = "Anfang "
        let range = NSRange(location: (source as NSString).length, length: 0)
        let result = MarkdownCommands.link(source: source, range: range)
        #expect(result.source == "Anfang [Text](https://)")
        // The placeholder label is selected so the user can overtype it.
        #expect(selectedText(result) == "Text")
    }

    @Test
    func linkInsertsAtCaretWithoutTouchingSurroundingText() {
        let source = "ab"
        let range = NSRange(location: 1, length: 0)
        let result = MarkdownCommands.link(source: source, range: range, url: "https://x")
        #expect(result.source == "a[Text](https://x)b")
        #expect(selectedText(result) == "Text")
    }

    // MARK: - Empty selection behavior for inline toggles

    @Test
    func boldEmptySelectionInsertsMarkersAndPlacesCaretBetweenThem() {
        let source = "ab"
        let range = NSRange(location: 1, length: 0)
        let result = MarkdownCommands.bold(source: source, range: range)
        #expect(result.source == "a****b")
        // Caret sits inside the markers, ready for typing, with no selection.
        #expect(result.selectedRange.length == 0)
        #expect(result.selectedRange.location == 3)
    }

    @Test
    func italicEmptySelectionInsertsMarkersAndPlacesCaretBetweenThem() {
        let source = "ab"
        let range = NSRange(location: 1, length: 0)
        let result = MarkdownCommands.italic(source: source, range: range)
        #expect(result.source == "a**b")
        #expect(result.selectedRange.length == 0)
        #expect(result.selectedRange.location == 2)
    }

    @Test
    func inlineCodeEmptySelectionInsertsMarkers() {
        let source = "xy"
        let range = NSRange(location: 0, length: 0)
        let result = MarkdownCommands.inlineCode(source: source, range: range)
        #expect(result.source == "``xy")
        #expect(result.selectedRange.length == 0)
        #expect(result.selectedRange.location == 1)
    }

    // MARK: - Robustness against degenerate ranges

    @Test
    func boldWithNotFoundLocationAppendsWithoutCorruptingSource() {
        let source = "Text"
        let range = NSRange(location: NSNotFound, length: 0)
        let result = MarkdownCommands.bold(source: source, range: range)
        // The original text survives unchanged at the front; markers land at the
        // clamped end of the string.
        #expect(result.source.hasPrefix("Text"))
        #expect(result.source == "Text****")
    }

    @Test
    func headingWithNotFoundLocationOperatesOnTrailingLineSafely() {
        let source = "letzte Zeile"
        let range = NSRange(location: NSNotFound, length: 0)
        let result = MarkdownCommands.heading(source: source, range: range, level: 1)
        // The clamp moves to the end of the source, whose line is the only line,
        // so the whole line gains the heading prefix without losing characters.
        #expect(result.source == "# letzte Zeile")
    }

    @Test
    func unorderedListOnEmptySourceDoesNotCrashAndStaysEmpty() {
        let source = ""
        let range = NSRange(location: 0, length: 0)
        let result = MarkdownCommands.unorderedList(source: source, range: range)
        // An empty document has no content line to prefix, so the source remains
        // empty and uncorrupted.
        #expect(result.source == "")
    }
}
