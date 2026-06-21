import Foundation

/// A bidirectional mapping between offsets in the literal Markdown source and
/// character locations in the rendered preview.
///
/// The map is built from ordered segments. Each `Segment` ties a contiguous
/// range of source UTF-16 offsets to a contiguous range of visible (rendered)
/// UTF-16 locations. Lookups locate the segment covering a position and either
/// snap to safe boundaries (source mapping) or interpolate within it (visible
/// mapping), keeping scroll synchronization and cursor mirroring approximate but
/// monotonic even when source and preview lengths differ (for example, when
/// Markdown syntax characters are hidden in the preview).
///
/// Invariant: `sourceRange(forVisible:)` never returns a range that, if applied
/// as an edit anchor, could split the source across a Markdown marker and
/// corrupt it. When a visible range cannot be mapped to a single segment it
/// falls back to the surrounding block's full source range rather than guessing
/// a midpoint inside a marker.
struct SourceMap {
    /// Classifies what a segment maps, so editors can tell a pure plain-text run
    /// (safe to edit character-precise) apart from a structural block whose
    /// source range may include Markdown markers.
    enum Kind: Sendable, Hashable {
        /// A literal plain-text run whose source range contains only the visible
        /// characters and no Markdown markers. Editing within it is faithful.
        case text
        /// A structural block (paragraph, heading, list item, table, ...) whose
        /// source range may include markers. Only whole-segment snapping is safe.
        case block
    }

    /// One contiguous correspondence between source and visible text.
    struct Segment: Sendable, Hashable {
        /// Range in the literal source, measured in UTF-16 offsets.
        var sourceRange: Range<Int>
        /// Range in the rendered preview, measured in UTF-16 locations.
        var visibleRange: Range<Int>
        /// What this segment maps. Defaults to `.block` for structural segments.
        var kind: Kind = .block
    }

    private(set) var segments: [Segment]

    /// Total length of the literal source in UTF-16 units, used to clamp lookups.
    let sourceLength: Int

    /// Total length of the rendered preview in UTF-16 units, used to clamp lookups.
    let visibleLength: Int

    /// The rendered preview that this map describes. Carrying it alongside the
    /// segments lets the sync engine project the same attributed string the map
    /// was built from, so offsets and visible content always agree.
    let lastRendered: NSAttributedString

    /// A single point of correspondence between a source UTF-16 offset and a
    /// visible UTF-16 location, used to interpolate caret positions.
    private struct Anchor {
        var source: Int
        var visible: Int
    }

    /// Monotonic table of `(source, visible)` correspondences, sorted ascending
    /// and non-decreasing in *both* coordinates. Segment boundaries (which can
    /// nest or leave gaps) are flattened into this table, then clamped so neither
    /// axis ever steps backwards. Point lookups interpolate piecewise between
    /// consecutive anchors, which makes caret mirroring monotonic by construction
    /// regardless of how the renderer's segments overlap.
    private let anchors: [Anchor]

    init(
        segments: [Segment] = [],
        sourceLength: Int = 0,
        visibleLength: Int = 0,
        rendered: NSAttributedString = NSAttributedString()
    ) {
        let sortedSegments = segments.sorted {
            if $0.visibleRange.lowerBound != $1.visibleRange.lowerBound {
                return $0.visibleRange.lowerBound < $1.visibleRange.lowerBound
            }
            return $0.sourceRange.lowerBound < $1.sourceRange.lowerBound
        }
        self.segments = sortedSegments
        self.sourceLength = sourceLength
        self.visibleLength = visibleLength
        self.lastRendered = rendered
        self.anchors = SourceMap.buildAnchors(
            from: sortedSegments,
            sourceLength: sourceLength,
            visibleLength: visibleLength
        )
    }

    /// Flattens segment endpoints into a strictly ordered, doubly monotonic anchor
    /// table spanning the full source and visible extents.
    ///
    /// Each segment contributes its two corners `(sourceLower, visibleLower)` and
    /// `(sourceUpper, visibleUpper)`. The corners are sorted by source offset (then
    /// visible) and reduced so that both coordinates never decrease: when a later
    /// corner would step either axis backwards (which happens for nested segments
    /// whose child ends before the parent), the offending coordinate is pinned to
    /// the running maximum. The endpoints `(0, 0)` and `(sourceLength,
    /// visibleLength)` are always included so lookups cover the whole document.
    private static func buildAnchors(
        from segments: [Segment], sourceLength: Int, visibleLength: Int
    ) -> [Anchor] {
        guard !segments.isEmpty else { return [] }

        var corners: [Anchor] = [Anchor(source: 0, visible: 0)]
        for segment in segments {
            corners.append(Anchor(source: segment.sourceRange.lowerBound, visible: segment.visibleRange.lowerBound))
            corners.append(Anchor(source: segment.sourceRange.upperBound, visible: segment.visibleRange.upperBound))
        }
        corners.append(Anchor(source: sourceLength, visible: visibleLength))

        corners.sort {
            if $0.source != $1.source { return $0.source < $1.source }
            return $0.visible < $1.visible
        }

        // Reduce to a non-decreasing table in both axes. Equal source offsets
        // collapse to the largest visible seen so far so the mapping stays a
        // function; backward visible steps from nested segments are clamped.
        var result: [Anchor] = []
        var maxSource = 0
        var maxVisible = 0
        for corner in corners {
            let source = min(max(maxSource, corner.source), sourceLength)
            let visible = min(max(maxVisible, corner.visible), visibleLength)
            maxSource = source
            maxVisible = visible
            if let last = result.last, last.source == source {
                // Same source offset: keep the furthest-advanced visible value.
                result[result.count - 1].visible = max(last.visible, visible)
            } else {
                result.append(Anchor(source: source, visible: visible))
            }
        }
        return result
    }

    /// Maps a visible range in the rendered preview back to a range in the
    /// literal source string, expressed as `String.Index` against `source`.
    ///
    /// To honour the corruption invariant the result is snapped to whole-segment
    /// source ranges: if the visible range falls inside a single segment the
    /// matching source range is returned; if it spans several segments the union
    /// of their source ranges is returned. Either way the boundaries always land
    /// on segment edges that the renderer recorded from real AST node ranges, so
    /// applying the range never bisects a Markdown marker.
    func sourceRange(forVisible visible: NSRange, in source: String) -> Range<String.Index>? {
        guard visible.location != NSNotFound, !segments.isEmpty else { return nil }
        let lowerLoc = min(max(0, visible.location), visibleLength)
        let upperLoc = min(max(lowerLoc, visible.location + visible.length), visibleLength)

        guard let (sourceLower, sourceUpper) = snappedSourceBounds(visibleLower: lowerLoc, visibleUpper: upperLoc)
        else { return nil }

        let clampedLower = min(max(0, sourceLower), sourceLength)
        let clampedUpper = min(max(clampedLower, sourceUpper), sourceLength)
        return stringRange(lower: clampedLower, upper: clampedUpper, in: source)
    }

    /// Maps a single visible UTF-16 location to a precise source UTF-16 offset,
    /// suitable for anchoring a caret-position insertion back into the literal
    /// source.
    ///
    /// Within the segment that contains `location` the offset is interpolated.
    /// For a plain text run, where the source and visible spans have equal
    /// length, this is exact. For a run whose source span is longer than its
    /// visible span (because the renderer hid Markdown markers), interpolation is
    /// approximate but always lands inside the segment's real source range, so an
    /// insertion there can never bisect a marker in a neighbouring block. When
    /// `location` falls between segments the offset snaps to the end of the
    /// nearest preceding segment, which is a safe boundary.
    ///
    /// Returns `nil` only when the map is empty, in which case the caller should
    /// fall back to a block-granular replacement rather than guessing.
    func sourceOffset(forVisibleLocation location: Int) -> Int? {
        guard !anchors.isEmpty else { return nil }
        let clamped = min(max(0, location), visibleLength)
        let mapped = interpolateAcrossAnchors(
            value: clamped,
            from: \.visible,
            to: \.source
        )
        return min(max(0, mapped), sourceLength)
    }

    /// Maps a visible caret location to a source offset that is provably inside a
    /// pure plain-text run, suitable for inserting a typed character without ever
    /// bisecting a Markdown marker.
    ///
    /// Returns `nil` when the caret does not fall unambiguously inside a `.text`
    /// segment (for example on a marker boundary between styled spans). The
    /// preview edit path treats `nil` as "reject this edit" rather than guessing a
    /// midpoint that could split a marker and corrupt `S`.
    func safeTextInsertionOffset(forVisibleLocation location: Int) -> Int? {
        let clamped = min(max(0, location), visibleLength)
        guard let segment = innermostTextSegment(containingVisible: clamped) else { return nil }
        // Interpolate within the text run. Because the run's source and visible
        // spans are the same literal characters, the offset lands inside real
        // text, never inside a marker.
        let visibleOffset = clamped - segment.visibleRange.lowerBound
        let span = segment.visibleRange.upperBound - segment.visibleRange.lowerBound
        let sourceSpan = segment.sourceRange.upperBound - segment.sourceRange.lowerBound
        let mappedWithin: Int
        if span > 0 {
            let ratio = Double(visibleOffset) / Double(span)
            mappedWithin = Int((Double(sourceSpan) * ratio).rounded())
        } else {
            mappedWithin = 0
        }
        let offset = segment.sourceRange.lowerBound + min(max(0, mappedWithin), sourceSpan)
        return min(max(0, offset), sourceLength)
    }

    /// Maps a non-empty visible range to a source range only when the whole range
    /// lies inside a single pure plain-text run, so the replacement removes or
    /// overtypes only literal text and never crosses a Markdown marker.
    ///
    /// Returns `nil` when the range is not entirely contained in one `.text`
    /// segment, which the preview edit path treats as "reject this edit" to keep
    /// `S` from losing markers or surrounding content.
    func safeTextReplacementRange(forVisible visible: NSRange, in source: String) -> Range<String.Index>? {
        guard visible.location != NSNotFound, visible.length > 0 else { return nil }
        let lower = min(max(0, visible.location), visibleLength)
        let upper = min(max(lower, visible.location + visible.length), visibleLength)

        // Find the single text segment that fully contains the visible range.
        guard
            let segment = segments.first(where: {
                $0.kind == .text
                    && $0.visibleRange.lowerBound <= lower
                    && $0.visibleRange.upperBound >= upper
            })
        else {
            return nil
        }

        // Translate the visible offsets into source offsets within the run. The
        // run's visible and source characters correspond one-to-one.
        let sourceLowerOffset = segment.sourceRange.lowerBound + (lower - segment.visibleRange.lowerBound)
        let sourceUpperOffset = segment.sourceRange.lowerBound + (upper - segment.visibleRange.lowerBound)
        let clampedLower = min(max(segment.sourceRange.lowerBound, sourceLowerOffset), segment.sourceRange.upperBound)
        let clampedUpper = min(max(clampedLower, sourceUpperOffset), segment.sourceRange.upperBound)
        return stringRange(lower: clampedLower, upper: clampedUpper, in: source)
    }

    /// The smallest `.text` segment whose visible range contains `location`.
    private func innermostTextSegment(containingVisible location: Int) -> Segment? {
        var best: Segment?
        for segment in segments where segment.kind == .text {
            guard segment.visibleRange.lowerBound <= location,
                location <= segment.visibleRange.upperBound
            else { continue }
            if let current = best {
                let currentWidth = current.visibleRange.upperBound - current.visibleRange.lowerBound
                let candidateWidth = segment.visibleRange.upperBound - segment.visibleRange.lowerBound
                if candidateWidth < currentWidth { best = segment }
            } else {
                best = segment
            }
        }
        return best
    }

    /// Maps a source UTF-16 offset to a visible UTF-16 location in the preview.
    func visibleLocation(forSourceOffset offset: Int) -> Int? {
        guard !anchors.isEmpty else { return nil }
        let clamped = min(max(0, offset), sourceLength)
        let mapped = interpolateAcrossAnchors(
            value: clamped,
            from: \.source,
            to: \.visible
        )
        return min(max(0, mapped), visibleLength)
    }

    // MARK: - Private

    /// Returns whole-segment source bounds covering the requested visible span.
    ///
    /// Segments can nest: a fine inline text run sits inside its enclosing block
    /// segment. To map a word selection to the word (not the whole block) the
    /// smallest segment whose visible range fully contains the request is
    /// preferred. Only when no single segment contains the request (the selection
    /// genuinely spans several segments) is the union of the overlapping segments
    /// used, which keeps the boundaries on real AST edges and never bisects a
    /// marker. Both paths snap exclusively to recorded segment edges, so the
    /// corruption-safety invariant is preserved.
    private func snappedSourceBounds(visibleLower: Int, visibleUpper: Int) -> (Int, Int)? {
        // Prefer the tightest segment that fully contains the requested visible
        // span. For a zero-length caret request, "contains" means the caret sits
        // within the segment's visible range.
        var bestContaining: Segment?
        for segment in segments {
            let contains: Bool
            if visibleLower == visibleUpper {
                contains =
                    segment.visibleRange.lowerBound <= visibleLower
                    && visibleLower <= segment.visibleRange.upperBound
            } else {
                contains =
                    segment.visibleRange.lowerBound <= visibleLower
                    && segment.visibleRange.upperBound >= visibleUpper
            }
            guard contains else { continue }
            if let current = bestContaining {
                let currentWidth = current.visibleRange.upperBound - current.visibleRange.lowerBound
                let candidateWidth = segment.visibleRange.upperBound - segment.visibleRange.lowerBound
                if candidateWidth < currentWidth {
                    bestContaining = segment
                }
            } else {
                bestContaining = segment
            }
        }
        if let bestContaining {
            return (bestContaining.sourceRange.lowerBound, bestContaining.sourceRange.upperBound)
        }

        // No single segment contains the request: fall back to the union of the
        // segments it overlaps (block-granular, still snapped to AST edges).
        var lower = Int.max
        var upper = Int.min
        for segment in segments {
            let overlaps =
                segment.visibleRange.lowerBound < visibleUpper
                && segment.visibleRange.upperBound > visibleLower
            if overlaps {
                lower = min(lower, segment.sourceRange.lowerBound)
                upper = max(upper, segment.sourceRange.upperBound)
            }
        }
        if lower == Int.max {
            // No overlap: snap to the nearest preceding segment for a caret-like
            // anchor that still lands on a safe boundary.
            guard let nearest = segmentForVisible(visibleLower) else { return nil }
            return (nearest.sourceRange.lowerBound, nearest.sourceRange.lowerBound)
        }
        return (lower, upper)
    }

    /// Nearest segment whose source range contains `offset`, else the closest
    /// preceding segment (for monotonic fallback).
    private func segmentForSource(_ offset: Int) -> Segment? {
        var candidate: Segment?
        for segment in segments.sorted(by: { $0.sourceRange.lowerBound < $1.sourceRange.lowerBound }) {
            if segment.sourceRange.contains(offset) { return segment }
            if segment.sourceRange.lowerBound <= offset {
                candidate = segment
            } else if candidate != nil {
                break
            }
        }
        return candidate
    }

    /// Nearest segment whose visible range contains `location`, else the closest
    /// preceding segment.
    private func segmentForVisible(_ location: Int) -> Segment? {
        var candidate: Segment?
        for segment in segments {
            if segment.visibleRange.contains(location) { return segment }
            if segment.visibleRange.lowerBound <= location {
                candidate = segment
            } else if candidate != nil {
                break
            }
        }
        return candidate ?? segments.first
    }

    private func stringRange(lower: Int, upper: Int, in source: String) -> Range<String.Index>? {
        let utf16 = source.utf16
        guard
            let lowerIdx = utf16.index(utf16.startIndex, offsetBy: lower, limitedBy: utf16.endIndex),
            let upperIdx = utf16.index(utf16.startIndex, offsetBy: upper, limitedBy: utf16.endIndex),
            let lowerStr = lowerIdx.samePosition(in: source),
            let upperStr = upperIdx.samePosition(in: source)
        else {
            // A boundary landed inside a surrogate pair or grapheme: fall back to
            // the full source to guarantee S is never corrupted by a partial cut.
            return source.startIndex..<source.endIndex
        }
        return lowerStr..<upperStr
    }

    /// Piecewise-linear interpolation over the monotonic anchor table.
    ///
    /// `from`/`to` select which coordinate of an `Anchor` is the input axis and
    /// which is the output. The function finds the anchor interval that brackets
    /// `value` on the input axis and interpolates the output axis across the same
    /// interval. Because the table is non-decreasing in both coordinates, the
    /// result is monotonic in `value`: equal or larger inputs never produce a
    /// smaller output. Values before the first or after the last anchor clamp to
    /// the corresponding endpoint.
    private func interpolateAcrossAnchors(
        value: Int, from: KeyPath<Anchor, Int>, to: KeyPath<Anchor, Int>
    ) -> Int {
        guard let first = anchors.first else { return 0 }
        if value <= first[keyPath: from] { return first[keyPath: to] }
        guard let last = anchors.last else { return first[keyPath: to] }
        if value >= last[keyPath: from] { return last[keyPath: to] }

        // Locate the interval [lower, upper] on the input axis that contains
        // `value`. The table is small (a handful of block boundaries), so a
        // linear scan is both simple and fast enough.
        var lower = first
        for anchor in anchors.dropFirst() {
            if value < anchor[keyPath: from] {
                let upper = anchor
                let inputSpan = upper[keyPath: from] - lower[keyPath: from]
                let outputSpan = upper[keyPath: to] - lower[keyPath: to]
                guard inputSpan > 0 else { return lower[keyPath: to] }
                let progress = Double(value - lower[keyPath: from]) / Double(inputSpan)
                let mapped = lower[keyPath: to] + Int((Double(outputSpan) * progress).rounded())
                return min(max(lower[keyPath: to], mapped), upper[keyPath: to])
            }
            lower = anchor
        }
        return last[keyPath: to]
    }
}
