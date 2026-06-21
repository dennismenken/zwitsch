import SwiftUI

/// A single line in a computed diff.
struct DiffLine: Identifiable, Hashable {
    enum Kind: Sendable {
        case context
        case inserted
        case removed
    }

    let id = UUID()
    let kind: Kind
    let text: String
}

/// Displays a line-oriented diff between two Markdown versions.
///
/// The diff is computed with a longest-common-subsequence pass over the lines of
/// the two inputs, producing context, inserted, and removed lines. This is a
/// read-only comparison view; it never edits either source.
struct DiffView: View {
    let oldText: String
    let newText: String

    private var lines: [DiffLine] {
        DiffView.computeDiff(old: oldText, new: newText)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(marker(for: line.kind))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(color(for: line.kind))
                            .frame(width: 14, alignment: .leading)
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(color(for: line.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 1)
                    .padding(.horizontal, 8)
                    .background(background(for: line.kind))
                }
            }
            .padding(.vertical, 4)
        }
        .frame(minWidth: 480, minHeight: 360)
    }

    private func marker(for kind: DiffLine.Kind) -> String {
        switch kind {
        case .context: return " "
        case .inserted: return "+"
        case .removed: return "-"
        }
    }

    private func color(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: return .primary
        case .inserted: return .green
        case .removed: return .red
        }
    }

    private func background(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: return .clear
        case .inserted: return Color.green.opacity(0.12)
        case .removed: return Color.red.opacity(0.12)
        }
    }

    /// Computes a line diff using the longest common subsequence of the two
    /// inputs. Lines present only in `new` are inserts; lines present only in
    /// `old` are removals; shared lines are context.
    ///
    /// Pure and free of view state, so it is `nonisolated` and callable from any
    /// context, including off the main actor.
    nonisolated static func computeDiff(old: String, new: String) -> [DiffLine] {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        let lcs = longestCommonSubsequenceTable(oldLines, newLines)

        var result: [DiffLine] = []
        var i = oldLines.count
        var j = newLines.count
        while i > 0 && j > 0 {
            if oldLines[i - 1] == newLines[j - 1] {
                result.append(DiffLine(kind: .context, text: oldLines[i - 1]))
                i -= 1
                j -= 1
            } else if lcs[i - 1][j] >= lcs[i][j - 1] {
                result.append(DiffLine(kind: .removed, text: oldLines[i - 1]))
                i -= 1
            } else {
                result.append(DiffLine(kind: .inserted, text: newLines[j - 1]))
                j -= 1
            }
        }
        while i > 0 {
            result.append(DiffLine(kind: .removed, text: oldLines[i - 1]))
            i -= 1
        }
        while j > 0 {
            result.append(DiffLine(kind: .inserted, text: newLines[j - 1]))
            j -= 1
        }
        return result.reversed()
    }

    nonisolated private static func longestCommonSubsequenceTable(_ a: [String], _ b: [String]) -> [[Int]] {
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        if a.isEmpty || b.isEmpty { return table }
        for i in 1...a.count {
            for j in 1...b.count {
                if a[i - 1] == b[j - 1] {
                    table[i][j] = table[i - 1][j - 1] + 1
                } else {
                    table[i][j] = max(table[i - 1][j], table[i][j - 1])
                }
            }
        }
        return table
    }
}
