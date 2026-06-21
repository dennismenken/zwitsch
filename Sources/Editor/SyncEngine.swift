import AppKit

/// Coordinates the relationship between the literal Markdown source and the two
/// editor panes. It owns the canonical string `S` and treats both panes as
/// projections of it.
///
/// Invariant: `S` is the single source of truth. The left pane shows `S`
/// literally; the right pane shows the rendered representation. Neither pane is
/// ever allowed to mutate `S` directly. Source edits replace `S` with the new
/// full text; preview edits arrive pre-translated into a source mutation by
/// `PreviewTextView`. The engine projects `S` back onto both panes and never
/// performs a lossy round trip through the parsed AST.
///
/// Re-rendering the preview from `S` is debounced so a burst of source
/// keystrokes does not thrash the renderer; highlighting is applied promptly so
/// the source pane stays legible while typing.
@MainActor
final class SyncEngine {
    /// Receives notifications when the canonical source changes through user
    /// interaction (either pane), so the window controller can track the dirty
    /// state and persist on demand.
    weak var delegate: SyncEngineDelegate?

    private weak var sourceTextView: SourceTextView?
    private weak var previewTextView: PreviewTextView?

    /// The canonical Markdown string. Everything else is a projection of this.
    private(set) var source: String = ""

    /// The most recent render map, used to translate preview ranges back to
    /// source ranges and to mirror caret positions across panes.
    private(set) var currentMap = SourceMap()

    /// Guards against feedback loops: while the engine is writing into a text
    /// view programmatically, the views' change notifications must be ignored.
    private(set) var isApplyingProgrammaticEdit = false

    /// Pending debounced preview render. Cancelled and replaced on each source
    /// edit so only the last keystroke in a burst triggers a render.
    private var pendingRender: DispatchWorkItem?

    /// Pending debounced source highlighting. Decoupled from typing the same way
    /// as the render so a burst of keystrokes only re-highlights once.
    private var pendingHighlight: DispatchWorkItem?

    /// Debounce interval for re-rendering the preview after a source edit.
    private let renderDebounce: TimeInterval = 0.04

    /// Debounce interval for re-highlighting the source pane after an edit.
    private let highlightDebounce: TimeInterval = 0.04

    /// Editor font size used for both source highlighting and preview rendering,
    /// so the two panes stay visually consistent with the user's setting.
    private let fontSize: CGFloat

    /// Above this UTF-16 length live re-highlighting and re-rendering on every
    /// keystroke become expensive enough to harm typing latency, so they are
    /// suspended for very large documents. The source pane still shows the raw
    /// text faithfully; only the decorative highlighting and the preview lag.
    private let liveStylingLengthLimit = 400_000

    /// Whether the current document exceeds the live-styling threshold.
    private var exceedsLiveStylingLimit: Bool {
        (source as NSString).length > liveStylingLengthLimit
    }

    init(
        sourceTextView: SourceTextView,
        previewTextView: PreviewTextView,
        fontSize: CGFloat = MarkdownHighlighter.defaultBaseSize
    ) {
        self.sourceTextView = sourceTextView
        self.previewTextView = previewTextView
        self.fontSize = fontSize
    }

    // MARK: - Loading and programmatic changes

    /// Sets the canonical source programmatically and projects it onto both
    /// panes immediately. Used when opening a profile or restoring a version.
    func setSource(_ newSource: String) {
        source = newSource
        renderNow()
        projectSourcePane()
        projectPreviewPane()
    }

    // MARK: - Source pane edits (left)

    /// Called by `SourceTextView` after the user edits the literal source. The
    /// view's full text becomes the new canonical `S`. Both the source
    /// highlighting and the preview render are debounced so a burst of keystrokes
    /// only re-styles once, keeping typing responsive even on large documents.
    ///
    /// While an IME composition is in progress the source pane carries marked
    /// text that AppKit styles itself; re-highlighting over the full range would
    /// stomp that marking, so highlighting is deferred until the composition is
    /// committed (the next change without marked text).
    func sourceDidChange(fullText: String) {
        guard !isApplyingProgrammaticEdit else { return }
        source = fullText
        if sourceTextView?.hasMarkedText() != true {
            scheduleHighlighting()
        }
        scheduleRender()
        delegate?.syncEngineDidMutateSource(self, origin: .source)
    }

    // MARK: - Preview pane edits (right)

    /// Applies a preview-originated mutation that has already been translated
    /// into a literal source replacement.
    ///
    /// - Parameters:
    ///   - sourceRange: the UTF-16 range in `S` to replace.
    ///   - replacement: the literal text to insert in its place.
    ///   - desiredVisibleCaret: the UTF-16 location in the *new* preview where
    ///     the caret should land after re-rendering, if it can be derived.
    ///
    /// The mutation is validated against bounds; an out-of-range mutation is
    /// rejected rather than risking corruption of `S`.
    @discardableResult
    func applyPreviewMutation(
        sourceRange: NSRange,
        replacement: String,
        caretSourceOffset: Int
    ) -> Bool {
        guard !isApplyingProgrammaticEdit else { return false }
        let ns = source as NSString
        guard sourceRange.location != NSNotFound,
            sourceRange.location >= 0,
            sourceRange.location + sourceRange.length <= ns.length
        else {
            return false
        }
        source = ns.replacingCharacters(in: sourceRange, with: replacement)
        renderNow()
        projectSourcePane()
        projectPreviewPane(caretSourceOffset: caretSourceOffset)
        delegate?.syncEngineDidMutateSource(self, origin: .preview)
        return true
    }

    /// Replaces the entire source with `newSource` (used by formatting commands
    /// that operate on the literal string) and restores a source-space selection.
    ///
    /// The selection is mirrored into the preview as a real range (start and end
    /// mapped through the source map), so the text a command just formatted stays
    /// visibly selected rather than collapsing to a caret at the block start.
    func replaceSource(_ newSource: String, sourceSelection: NSRange) {
        source = newSource
        renderNow()
        projectSourcePane(selection: clampToSource(sourceSelection))
        projectPreviewPane(
            caretSourceOffset: sourceSelection.location,
            sourceSelectionLength: sourceSelection.length
        )
        delegate?.syncEngineDidMutateSource(self, origin: .command)
    }

    // MARK: - Projection

    /// Writes `S` into the source pane verbatim and applies highlighting.
    private func projectSourcePane(selection: NSRange? = nil) {
        guard let sourceTextView else { return }
        let previousSelection = selection ?? sourceTextView.selectedRange()
        isApplyingProgrammaticEdit = true
        if sourceTextView.string != source {
            sourceTextView.string = source
        }
        applyHighlighting()
        sourceTextView.setSelectedRange(clampToSource(previousSelection))
        isApplyingProgrammaticEdit = false
    }

    /// Writes the rendered representation of `S` into the preview pane, optionally
    /// placing the caret near a source offset.
    ///
    /// When `sourceSelectionLength` is greater than zero both ends of the source
    /// selection are mapped into visible locations to reconstruct a real
    /// selection, so a formatting command keeps its target highlighted. A
    /// zero-length selection, or an end that cannot be mapped, falls back to a
    /// caret at the start location, which is the correct behaviour for a
    /// preview-originated insertion.
    private func projectPreviewPane(caretSourceOffset: Int? = nil, sourceSelectionLength: Int = 0) {
        guard let previewTextView else { return }
        isApplyingProgrammaticEdit = true
        previewTextView.setRendered(currentMap.lastRendered)
        if let offset = caretSourceOffset,
            let visibleStart = currentMap.visibleLocation(forSourceOffset: offset)
        {
            let length = (previewTextView.string as NSString).length
            let start = min(max(0, visibleStart), length)
            if sourceSelectionLength > 0,
                let visibleEnd = currentMap.visibleLocation(forSourceOffset: offset + sourceSelectionLength)
            {
                let end = min(max(start, visibleEnd), length)
                previewTextView.setSelectedRange(NSRange(location: start, length: end - start))
            } else {
                previewTextView.setSelectedRange(NSRange(location: start, length: 0))
            }
        }
        isApplyingProgrammaticEdit = false
    }

    // MARK: - Rendering

    /// Schedules a debounced render of the preview from the current source.
    ///
    /// The work item is always dispatched onto the main queue, so it executes in
    /// the main actor's context. `assumeIsolated` documents that invariant to the
    /// compiler without introducing an extra `Task` hop that would lose the tight
    /// cancellation semantics a `DispatchWorkItem` provides.
    private func scheduleRender() {
        pendingRender?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderNow()
                self.projectPreviewPane()
            }
        }
        pendingRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + renderDebounce, execute: work)
    }

    /// Schedules a debounced re-highlighting of the source pane.
    private func scheduleHighlighting() {
        pendingHighlight?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyHighlighting()
            }
        }
        pendingHighlight = work
        DispatchQueue.main.asyncAfter(deadline: .now() + highlightDebounce, execute: work)
    }

    /// Renders `S` synchronously, refreshing the cached source map.
    private func renderNow() {
        pendingRender?.cancel()
        pendingRender = nil
        let result = MarkdownRenderer.render(source, bodySize: fontSize)
        currentMap = result.sourceMap
    }

    /// Applies source highlighting in place without changing characters.
    ///
    /// For very large documents the per-keystroke full reparse and restyle is too
    /// costly, so highlighting is skipped (the storage keeps the plain base
    /// attributes); the literal text remains correct and editable.
    private func applyHighlighting() {
        pendingHighlight?.cancel()
        pendingHighlight = nil
        guard let storage = sourceTextView?.textStorage else { return }
        guard !exceedsLiveStylingLimit else { return }
        MarkdownHighlighter.apply(to: storage, source: source, baseSize: fontSize)
    }

    // MARK: - Helpers

    private func clampToSource(_ range: NSRange) -> NSRange {
        let length = (source as NSString).length
        let location = min(max(0, range.location == NSNotFound ? length : range.location), length)
        let maxLength = length - location
        let clampedLength = min(max(0, range.length), maxLength)
        return NSRange(location: location, length: clampedLength)
    }
}

/// Origin of a source mutation, reported to the delegate.
enum SyncEngineMutationOrigin: Sendable {
    case source
    case preview
    case command
}

/// Receives canonical-source change notifications from the engine.
@MainActor
protocol SyncEngineDelegate: AnyObject {
    func syncEngineDidMutateSource(_ engine: SyncEngine, origin: SyncEngineMutationOrigin)
}
