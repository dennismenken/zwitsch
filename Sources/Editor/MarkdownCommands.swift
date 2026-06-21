import Foundation

/// Pure text transforms used by the bubble toolbar to apply Markdown formatting
/// to a selection within the literal source string.
///
/// Every command operates on the literal source `String` and an `NSRange`
/// selection, returning the new full source together with the range that should
/// be selected afterwards. The transforms are deliberately string based so they
/// never depend on a parsed representation and can be unit tested in isolation.
///
/// Inline commands (bold, italic, strikethrough, inline code) toggle: when the
/// selection is already wrapped in the marker the marker is removed, otherwise it
/// is added. Line commands (heading, blockquote, unordered list) toggle their
/// per-line prefix the same way. All commands are robust against empty
/// selections and against selections that sit at string boundaries.
enum MarkdownCommands {
    /// Result of a transform: the rewritten source and the selection to restore.
    struct Result: Equatable {
        var source: String
        var selectedRange: NSRange
    }

    // MARK: - Inline toggles

    /// Toggles bold (`**`) around the selection.
    static func bold(source: String, range: NSRange) -> Result {
        toggleInline(source: source, range: range, marker: "**")
    }

    /// Toggles italic (`*`) around the selection.
    static func italic(source: String, range: NSRange) -> Result {
        toggleInline(source: source, range: range, marker: "*")
    }

    /// Toggles strikethrough (`~~`) around the selection.
    static func strikethrough(source: String, range: NSRange) -> Result {
        toggleInline(source: source, range: range, marker: "~~")
    }

    /// Toggles inline code (`` ` ``) around the selection.
    static func inlineCode(source: String, range: NSRange) -> Result {
        toggleInline(source: source, range: range, marker: "`")
    }

    /// Wraps the selection in `marker` on both sides without toggling. Retained
    /// for callers that want unconditional wrapping; toggling commands above are
    /// preferred for the toolbar.
    static func wrap(source: String, range: NSRange, marker: String) -> Result {
        let ns = source as NSString
        let safeRange = clamp(range, to: ns.length)
        let selected = ns.substring(with: safeRange)
        let replacement = marker + selected + marker
        let newSource = ns.replacingCharacters(in: safeRange, with: replacement)
        let markerLength = (marker as NSString).length
        let newSelection = NSRange(location: safeRange.location + markerLength, length: safeRange.length)
        return Result(source: newSource, selectedRange: newSelection)
    }

    // MARK: - Line toggles

    /// Applies a heading of the given level to every line touched by the
    /// selection. Existing heading markers on those lines are replaced; selecting
    /// the same level again removes the markers (toggle off).
    static func heading(source: String, range: NSRange, level: Int) -> Result {
        let clampedLevel = min(max(1, level), 6)
        let prefix = String(repeating: "#", count: clampedLevel) + " "
        let ns = source as NSString
        let lineRange = ns.lineRange(for: clamp(range, to: ns.length))
        let block = ns.substring(with: lineRange)
        let (lines, hasTrailingNewline) = splitLines(block)

        // Toggle off only when every non-empty content line already carries the
        // exact requested level; otherwise normalise all lines to the level.
        let contentLines = lines.filter { !$0.isEmpty }
        let allAtLevel =
            !contentLines.isEmpty
            && contentLines.allSatisfy {
                headingLevel(of: $0) == clampedLevel
            }

        var rebuilt: [String] = []
        for line in lines {
            if line.isEmpty {
                rebuilt.append(line)
                continue
            }
            let bare = stripHeading(from: line)
            rebuilt.append(allAtLevel ? bare : prefix + bare)
        }
        return replaceBlock(
            ns: ns,
            lineRange: lineRange,
            rebuilt: rebuilt,
            hasTrailingNewline: hasTrailingNewline
        )
    }

    /// Toggles a blockquote (`> `) prefix on every line touched by the selection.
    /// If every content line is already quoted the prefix is removed.
    static func blockquote(source: String, range: NSRange) -> Result {
        togglePrefix(source: source, range: range, prefix: "> ") { line in
            quotePrefixLength(of: line)
        }
    }

    /// Toggles an unordered list (`- `) prefix on every line touched by the
    /// selection. If every content line is already a list item the prefix is
    /// removed.
    static func unorderedList(source: String, range: NSRange) -> Result {
        togglePrefix(source: source, range: range, prefix: "- ") { line in
            unorderedPrefixLength(of: line)
        }
    }

    /// Turns each selected line into an ordered list item by prefixing an
    /// incrementing `N. ` marker. If every content line is already an ordered
    /// item the numbering is removed.
    static func orderedList(source: String, range: NSRange) -> Result {
        let ns = source as NSString
        let lineRange = ns.lineRange(for: clamp(range, to: ns.length))
        let block = ns.substring(with: lineRange)
        let (lines, hasTrailingNewline) = splitLines(block)

        let contentLines = lines.filter { !$0.isEmpty }
        let allNumbered =
            !contentLines.isEmpty
            && contentLines.allSatisfy {
                orderedPrefixLength(of: $0) > 0
            }

        var rebuilt: [String] = []
        var number = 1
        for line in lines {
            if line.isEmpty {
                rebuilt.append(line)
                continue
            }
            if allNumbered {
                rebuilt.append(stripPrefix(line, length: orderedPrefixLength(of: line)))
            } else {
                let bare = stripPrefix(line, length: orderedPrefixLength(of: line))
                rebuilt.append("\(number). " + bare)
                number += 1
            }
        }
        return replaceBlock(
            ns: ns,
            lineRange: lineRange,
            rebuilt: rebuilt,
            hasTrailingNewline: hasTrailingNewline
        )
    }

    /// Inserts a Markdown link around the selection. The selected text becomes
    /// the link label; if empty a `Text` placeholder label is used.
    static func link(source: String, range: NSRange, url: String = "https://") -> Result {
        let ns = source as NSString
        let safeRange = clamp(range, to: ns.length)
        let selected = ns.substring(with: safeRange)
        let label = selected.isEmpty ? "Text" : selected
        let replacement = "[\(label)](\(url))"
        let newSource = ns.replacingCharacters(in: safeRange, with: replacement)
        // Select the label so the user can immediately overtype it.
        let newSelection = NSRange(location: safeRange.location + 1, length: (label as NSString).length)
        return Result(source: newSource, selectedRange: newSelection)
    }

    // MARK: - Inline toggle core

    /// Adds or removes a paired inline `marker` around the selection.
    ///
    /// Detection covers two cases: the markers sit just outside the selection in
    /// the surrounding source (the common situation after a previous toggle), or
    /// the selection itself already begins and ends with the marker. In both
    /// cases the markers are removed; otherwise they are added.
    private static func toggleInline(source: String, range: NSRange, marker: String) -> Result {
        let ns = source as NSString
        let safeRange = clamp(range, to: ns.length)
        let markerNS = marker as NSString
        let markerLen = markerNS.length

        // Case 1: markers wrap the selection from outside.
        if safeRange.location >= markerLen,
            safeRange.location + safeRange.length + markerLen <= ns.length
        {
            let before = NSRange(location: safeRange.location - markerLen, length: markerLen)
            let after = NSRange(location: safeRange.location + safeRange.length, length: markerLen)
            if ns.substring(with: before) == marker, ns.substring(with: after) == marker {
                let outer = NSRange(
                    location: safeRange.location - markerLen,
                    length: safeRange.length + 2 * markerLen
                )
                let inner = ns.substring(with: safeRange)
                let newSource = ns.replacingCharacters(in: outer, with: inner)
                let newSelection = NSRange(location: outer.location, length: safeRange.length)
                return Result(source: newSource, selectedRange: newSelection)
            }
        }

        // Case 2: the selection itself is wrapped in the marker.
        if safeRange.length >= 2 * markerLen {
            let selected = ns.substring(with: safeRange)
            let selectedNS = selected as NSString
            if selectedNS.hasPrefix(marker), selectedNS.hasSuffix(marker) {
                let innerRange = NSRange(location: markerLen, length: selectedNS.length - 2 * markerLen)
                let inner = selectedNS.substring(with: innerRange)
                let newSource = ns.replacingCharacters(in: safeRange, with: inner)
                let newSelection = NSRange(location: safeRange.location, length: (inner as NSString).length)
                return Result(source: newSource, selectedRange: newSelection)
            }
        }

        // No markers found: add them and keep the original content selected.
        let selected = ns.substring(with: safeRange)
        let replacement = marker + selected + marker
        let newSource = ns.replacingCharacters(in: safeRange, with: replacement)
        let newSelection = NSRange(location: safeRange.location + markerLen, length: safeRange.length)
        return Result(source: newSource, selectedRange: newSelection)
    }

    // MARK: - Line prefix core

    /// Toggles a uniform line `prefix` over every line in the selection.
    ///
    /// `existingPrefixLength` returns the length of an already-present prefix on a
    /// given line (zero if absent). When every content line already carries the
    /// prefix the toggle strips it; otherwise it is added to every content line.
    private static func togglePrefix(
        source: String,
        range: NSRange,
        prefix: String,
        existingPrefixLength: (String) -> Int
    ) -> Result {
        let ns = source as NSString
        let lineRange = ns.lineRange(for: clamp(range, to: ns.length))
        let block = ns.substring(with: lineRange)
        let (lines, hasTrailingNewline) = splitLines(block)

        let contentLines = lines.filter { !$0.isEmpty }
        let allPrefixed =
            !contentLines.isEmpty
            && contentLines.allSatisfy {
                existingPrefixLength($0) > 0
            }

        var rebuilt: [String] = []
        for line in lines {
            if line.isEmpty {
                rebuilt.append(line)
                continue
            }
            if allPrefixed {
                rebuilt.append(stripPrefix(line, length: existingPrefixLength(line)))
            } else {
                rebuilt.append(prefix + line)
            }
        }
        return replaceBlock(
            ns: ns,
            lineRange: lineRange,
            rebuilt: rebuilt,
            hasTrailingNewline: hasTrailingNewline
        )
    }

    /// Splits a block obtained from `NSString.lineRange` into its lines, tracking
    /// whether the block ended with a newline so it can be reconstructed exactly.
    private static func splitLines(_ block: String) -> (lines: [String], hasTrailingNewline: Bool) {
        if block.isEmpty { return ([""], false) }
        var content = block
        var hasTrailingNewline = false
        if content.hasSuffix("\n") {
            hasTrailingNewline = true
            content.removeLast()
        }
        return (content.components(separatedBy: "\n"), hasTrailingNewline)
    }

    /// Rebuilds the block string from its lines and replaces it in `ns`, choosing
    /// a selection that spans the rewritten block.
    private static func replaceBlock(
        ns: NSString,
        lineRange: NSRange,
        rebuilt: [String],
        hasTrailingNewline: Bool
    ) -> Result {
        var replacement = rebuilt.joined(separator: "\n")
        if hasTrailingNewline { replacement += "\n" }
        let newSource = ns.replacingCharacters(in: lineRange, with: replacement)
        let newSelection = NSRange(location: lineRange.location, length: (replacement as NSString).length)
        return Result(source: newSource, selectedRange: newSelection)
    }

    /// Removes the first `length` characters from `line` (by Unicode scalar count
    /// as produced by the prefix detectors), returning the remainder.
    private static func stripPrefix(_ line: String, length: Int) -> String {
        guard length > 0 else { return line }
        let ns = line as NSString
        guard length <= ns.length else { return "" }
        return ns.substring(from: length)
    }

    // MARK: - Prefix detection

    /// Heading level of a line (number of leading `#` followed by a space), or 0.
    private static func headingLevel(of line: String) -> Int {
        let ns = line as NSString
        var hashes = 0
        while hashes < ns.length, ns.character(at: hashes) == 0x23 { hashes += 1 }
        guard hashes >= 1, hashes <= 6 else { return 0 }
        if hashes < ns.length, ns.character(at: hashes) == 0x20 { return hashes }
        // A bare run of hashes that fills the line still counts as that level.
        if hashes == ns.length { return hashes }
        return 0
    }

    /// Strips a leading heading marker (`#`… plus an optional space) from a line.
    private static func stripHeading(from line: String) -> String {
        let ns = line as NSString
        var index = 0
        while index < ns.length, ns.character(at: index) == 0x23 { index += 1 }
        guard index >= 1, index <= 6 else { return line }
        if index < ns.length, ns.character(at: index) == 0x20 { index += 1 }
        return ns.substring(from: index)
    }

    /// Length of a leading blockquote prefix (`>` plus an optional space), or 0.
    private static func quotePrefixLength(of line: String) -> Int {
        let ns = line as NSString
        guard ns.length >= 1, ns.character(at: 0) == 0x3E else { return 0 }  // '>'
        if ns.length >= 2, ns.character(at: 1) == 0x20 { return 2 }
        return 1
    }

    /// Length of a leading unordered list prefix (`-`, `*`, or `+` plus a space).
    private static func unorderedPrefixLength(of line: String) -> Int {
        let ns = line as NSString
        guard ns.length >= 2 else { return 0 }
        let first = ns.character(at: 0)
        let isBullet = first == 0x2D || first == 0x2A || first == 0x2B  // '-' '*' '+'
        guard isBullet, ns.character(at: 1) == 0x20 else { return 0 }
        return 2
    }

    /// Length of a leading ordered list prefix (`N.` or `N)` plus a space), or 0.
    private static func orderedPrefixLength(of line: String) -> Int {
        let ns = line as NSString
        var index = 0
        while index < ns.length, isASCIIDigit(ns.character(at: index)) { index += 1 }
        guard index >= 1, index < ns.length else { return 0 }
        let delimiter = ns.character(at: index)
        guard delimiter == 0x2E || delimiter == 0x29 else { return 0 }  // '.' or ')'
        index += 1
        guard index < ns.length, ns.character(at: index) == 0x20 else { return 0 }
        return index + 1
    }

    private static func isASCIIDigit(_ unit: unichar) -> Bool {
        unit >= 0x30 && unit <= 0x39
    }

    // MARK: - Range clamping

    private static func clamp(_ range: NSRange, to length: Int) -> NSRange {
        guard range.location != NSNotFound else {
            return NSRange(location: length, length: 0)
        }
        let location = min(max(0, range.location), length)
        let maxLength = length - location
        let clampedLength = min(max(0, range.length), maxLength)
        return NSRange(location: location, length: clampedLength)
    }
}
