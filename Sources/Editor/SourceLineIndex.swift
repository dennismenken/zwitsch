import Foundation
import Markdown

/// Precomputed index of line starts for a source string, used to convert
/// swift-markdown `SourceLocation` values (1-based line and column) into
/// UTF-16 offsets quickly and correctly.
///
/// swift-markdown reports columns as 1-based counts of UTF-8 code units from the
/// start of the line. To map those back into the source string we walk the line
/// in UTF-8, accumulating the matching UTF-16 length, which keeps multibyte and
/// astral characters aligned with `NSString`/`NSTextStorage` offsets.
///
/// Building the index once and reusing it turns repeated location lookups from a
/// per-call full rescan into a binary search plus a short in-line walk.
struct SourceLineIndex {
    private let source: String
    private let nsLength: Int
    /// UTF-16 offset of the first character of each line, indexed by `line - 1`.
    private let lineStartUTF16: [Int]
    /// UTF-8 offset of the first byte of each line, indexed by `line - 1`.
    private let lineStartUTF8: [Int]
    private let utf8: [UInt8]

    init(source: String) {
        self.source = source
        self.nsLength = (source as NSString).length
        let bytes = Array(source.utf8)
        self.utf8 = bytes

        var startsUTF16: [Int] = [0]
        var startsUTF8: [Int] = [0]
        var utf16Offset = 0
        var utf8Offset = 0
        let scalars = source.unicodeScalars
        for scalar in scalars {
            let scalarUTF16 = scalar.value > 0xFFFF ? 2 : 1
            let scalarUTF8 = UTF8.width(scalar)
            utf16Offset += scalarUTF16
            utf8Offset += scalarUTF8
            if scalar == "\n" {
                startsUTF16.append(utf16Offset)
                startsUTF8.append(utf8Offset)
            }
        }
        self.lineStartUTF16 = startsUTF16
        self.lineStartUTF8 = startsUTF8
    }

    /// Total length of the source measured in UTF-16 code units.
    var utf16Length: Int { nsLength }

    /// Converts a `SourceLocation` (1-based line/column over UTF-8) into a
    /// clamped UTF-16 offset suitable for `NSRange` construction.
    func utf16Offset(for location: SourceLocation) -> Int {
        let line = max(1, location.line)
        let column = max(1, location.column)
        let lineIndex = min(line - 1, lineStartUTF16.count - 1)
        guard lineIndex >= 0 else { return 0 }

        var byteOffset = lineStartUTF8[lineIndex]
        var utf16Offset = lineStartUTF16[lineIndex]
        var advancedBytes = 0
        let targetBytes = column - 1

        // Walk forward over the line in UTF-8, accumulating the matching UTF-16
        // length, until the requested column (in UTF-8 units) is reached or the
        // line ends.
        while advancedBytes < targetBytes, byteOffset < utf8.count {
            let byte = utf8[byteOffset]
            if byte == 0x0A { break }  // newline terminates the line
            let charWidth = SourceLineIndex.utf8SequenceLength(leadingByte: byte)
            // A code point occupying `charWidth` UTF-8 bytes occupies one UTF-16
            // unit for the BMP (1-3 bytes) and two for astral planes (4 bytes).
            let utf16Width = charWidth == 4 ? 2 : 1
            byteOffset += charWidth
            advancedBytes += charWidth
            utf16Offset += utf16Width
        }
        return min(max(0, utf16Offset), nsLength)
    }

    /// Number of UTF-8 bytes in the code unit beginning with `leadingByte`.
    private static func utf8SequenceLength(leadingByte: UInt8) -> Int {
        if leadingByte & 0x80 == 0 { return 1 }
        if leadingByte & 0xE0 == 0xC0 { return 2 }
        if leadingByte & 0xF0 == 0xE0 { return 3 }
        if leadingByte & 0xF8 == 0xF0 { return 4 }
        return 1
    }
}

extension UTF8 {
    /// UTF-8 byte width of a Unicode scalar.
    fileprivate static func width(_ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x0000...0x007F: return 1
        case 0x0080...0x07FF: return 2
        case 0x0800...0xFFFF: return 3
        default: return 4
        }
    }
}
