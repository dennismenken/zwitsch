import AppKit
import SwiftUI

/// Window controller for the split Markdown editor.
///
/// It hosts an `EditorSplitView`, drives a `SyncEngine` that keeps the canonical
/// source `S` and projects it onto both panes, persists edits back into the
/// `ProfileLibrary` on demand, and applies formatting requested through the
/// `BubbleToolbar`. The literal source is the single source of truth; saving
/// writes that string back to the profile (which snapshots it and updates the
/// active file when the profile is active).
@MainActor
final class EditorWindowController: NSWindowController {
    private let profileID: UUID
    private let library: ProfileLibrary
    private let settings: Settings

    private let splitView: EditorSplitView
    private let syncEngine: SyncEngine
    private let bubbleToolbar = BubbleToolbar()

    /// The source last persisted to disk. The editor is dirty when the engine's
    /// current source differs from this baseline.
    private var savedSource: String = ""

    /// Whether an unsaved edit is present relative to `savedSource`.
    private var isDirty: Bool {
        syncEngine.source != savedSource
    }

    /// Hosts the version history panel when it is open.
    private var versionsWindow: NSWindow?

    /// Local key monitor that delivers Cmd-S to the editor even though the app is
    /// a menu bar accessory without a standard application menu.
    private var keyMonitor: Any?

    /// Set once the initial divider position has been applied, so transient
    /// layout notifications before then do not overwrite the stored split ratio.
    private var hasAppliedInitialSplit = false

    /// Tracks open editors per profile so a second request focuses the existing
    /// window instead of spawning a duplicate.
    private static var openControllers: [UUID: EditorWindowController] = [:]

    // MARK: - Toolbar identifiers

    private enum ToolbarItem {
        static let save = NSToolbarItem.Identifier("de.init4.editor.save")
        static let versions = NSToolbarItem.Identifier("de.init4.editor.versions")
    }

    // MARK: - Presentation

    /// Shows the editor for a profile, reusing an existing window if present.
    @discardableResult
    static func show(profileID: UUID, library: ProfileLibrary, settings: Settings) -> EditorWindowController {
        if let existing = openControllers[profileID] {
            existing.showWindow(nil)
            if let window = existing.window {
                AppActivation.present(window)
            }
            return existing
        }
        let controller = EditorWindowController(profileID: profileID, library: library, settings: settings)
        openControllers[profileID] = controller
        controller.showWindow(nil)
        if let window = controller.window {
            AppActivation.present(window)
        }
        return controller
    }

    // MARK: - Initialization

    init(profileID: UUID, library: ProfileLibrary, settings: Settings) {
        self.profileID = profileID
        self.library = library
        self.settings = settings

        let fontSize = CGFloat(settings.editorFontSize)
        let split = EditorSplitView(frame: NSRect(x: 0, y: 0, width: 960, height: 600), fontSize: fontSize)
        self.splitView = split
        self.syncEngine = SyncEngine(
            sourceTextView: split.sourceTextView,
            previewTextView: split.previewTextView,
            fontSize: fontSize
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 640, height: 400)
        window.center()
        window.contentView = split

        super.init(window: window)

        window.delegate = self
        configureTitle()
        configureToolbar()
        wireEditor()
        loadContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("EditorWindowController does not support NSCoder initialization")
    }

    // MARK: - Setup

    private func configureTitle() {
        window?.title = currentProfileName
        updateDocumentEdited()
    }

    private var currentProfileName: String {
        let name = library.profiles.first(where: { $0.id == profileID })?.name ?? "Profil"
        return "CLAUDE.md \u{2013} \(name)"
    }

    private func configureToolbar() {
        let toolbar = NSToolbar(identifier: "de.init4.editor.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified
    }

    private func wireEditor() {
        // The engine drives both panes; the source view reports edits to it.
        splitView.sourceTextView.syncEngine = syncEngine
        syncEngine.delegate = self
        bubbleToolbar.toolbarDelegate = self

        // A plain click in the preview mirrors the caret into the source pane so
        // the user can continue editing the matching place in the source.
        splitView.previewTextView.onCaretClick = { [weak self] visibleLocation in
            self?.syncPreviewCaretToSource(visibleLocation)
        }

        // The bubble toolbar follows the preview selection.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(previewSelectionDidChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: splitView.previewTextView
        )
        // Mirror the preview caret to the source pane while the source pane is
        // edited, keeping the panes loosely aligned for scrolling.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sourceSelectionDidChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: splitView.sourceTextView
        )
        // Persist the divider position whenever the user moves it.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(splitViewDidResize(_:)),
            name: NSSplitView.didResizeSubviewsNotification,
            object: splitView
        )
        installKeyMonitor()
    }

    /// Installs a local key-down monitor that routes Cmd-S to the save action
    /// when this editor window is key. A menu bar accessory app has no standard
    /// application menu, so the system Save binding is not otherwise delivered.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard self.window?.isKeyWindow == true else { return event }
            let isCommand = event.modifierFlags.contains(.command)
            let isPlainCommand =
                !event.modifierFlags.contains(.option)
                && !event.modifierFlags.contains(.control)
            if isCommand, isPlainCommand, event.charactersIgnoringModifiers?.lowercased() == "s" {
                self.save()
                return nil
            }
            return event
        }
    }

    @objc private func splitViewDidResize(_ notification: Notification) {
        guard hasAppliedInitialSplit else { return }
        let width = splitView.bounds.width
        guard width > 0 else { return }
        let position = splitView.dividerPosition
        guard position > 0 else { return }
        let ratio = min(max(0.2, Double(position / width)), 0.8)
        settings.editorSplitRatio = ratio
    }

    private func loadContent() {
        let content = library.content(of: profileID)
        savedSource = content
        syncEngine.setSource(content)
        let ratio = CGFloat(settings.editorSplitRatio)
        splitView.applyInitialSplit(ratio: ratio)
        hasAppliedInitialSplit = true
        updateDocumentEdited()
    }

    // MARK: - Persistence

    /// Persists the current source if it differs from the saved baseline.
    ///
    /// Before writing, the currently persisted profile content is re-read and
    /// compared against the baseline the editor loaded. When it diverges (a
    /// version restore from the menu, a drift reconciliation, or another path
    /// changed the profile while this editor was open) the user is asked how to
    /// resolve the conflict instead of blindly overwriting the other change.
    ///
    /// - Returns: `true` when the save completed (or there was nothing to save or
    ///   the user resolved the conflict), `false` when the user cancelled or the
    ///   write failed, so callers like `windowShouldClose` keep the window open.
    @discardableResult
    private func save() -> Bool {
        guard isDirty else { return true }

        let persisted = library.content(of: profileID)
        if persisted != savedSource {
            switch resolveSaveConflict(persisted: persisted) {
            case .keepMine:
                break  // fall through and overwrite with the editor's content
            case .takeTheirs:
                adoptExternalContent(persisted)
                return true
            case .cancel:
                return false
            }
        }

        return persist(syncEngine.source)
    }

    /// Writes `content` to the profile, updating the dirty baseline only on
    /// success. On failure the document stays dirty and the error is surfaced so
    /// the edit is never lost and the user can retry.
    private func persist(_ content: String) -> Bool {
        do {
            try library.updateContent(of: profileID, to: content)
            savedSource = content
            updateDocumentEdited()
            return true
        } catch {
            presentSaveError()
            updateDocumentEdited()
            return false
        }
    }

    /// Loads externally changed content into the editor as the new baseline,
    /// discarding the local edit in favor of the other change.
    private func adoptExternalContent(_ content: String) {
        bubbleToolbar.dismiss()
        savedSource = content
        syncEngine.setSource(content)
        updateDocumentEdited()
    }

    /// Result of asking the user how to resolve a save conflict.
    private enum SaveConflictResolution {
        case keepMine
        case takeTheirs
        case cancel
    }

    private func resolveSaveConflict(persisted: String) -> SaveConflictResolution {
        let alert = NSAlert()
        alert.messageText = "Konflikt beim Speichern"
        alert.informativeText =
            "Der Profilinhalt wurde ge\u{00E4}ndert, w\u{00E4}hrend dieser Editor ge\u{00F6}ffnet war. M\u{00F6}chtest du deine \u{00C4}nderungen speichern und den anderen Stand \u{00FC}berschreiben, oder den anderen Stand laden und deine \u{00C4}nderungen verwerfen?"
        alert.addButton(withTitle: "Meine speichern")
        alert.addButton(withTitle: "Anderen laden")
        alert.addButton(withTitle: "Abbrechen")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .keepMine
        case .alertSecondButtonReturn:
            return .takeTheirs
        default:
            return .cancel
        }
    }

    private func presentSaveError() {
        let alert = NSAlert()
        alert.messageText = "Speichern fehlgeschlagen"
        alert.informativeText =
            "Die \u{00C4}nderungen konnten nicht gespeichert werden. Bitte pr\u{00FC}fe die Schreibrechte und den verf\u{00FC}gbaren Speicherplatz und versuche es erneut. Deine \u{00C4}nderungen bleiben im Editor erhalten."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Standard responder-chain Save action, also wired to the toolbar's Save
    /// item and the editor's Cmd-S key monitor. Persisting is idempotent: it is a
    /// no-op when nothing changed.
    @objc func saveDocument(_ sender: Any?) {
        save()
    }

    private func updateDocumentEdited() {
        window?.isDocumentEdited = isDirty
        window?.toolbar?.validateVisibleItems()
    }

    // MARK: - Versions

    @objc private func showVersions(_ sender: Any?) {
        if let existing = versionsWindow {
            AppActivation.present(existing)
            return
        }
        let hosting = NSHostingController(
            rootView: EditorVersionHistoryView(
                profileID: profileID,
                library: library,
                currentSourceProvider: { [weak self] in
                    self?.syncEngine.source ?? ""
                },
                onRestore: { [weak self] content in
                    self?.applyRestoredVersion(content)
                }
            )
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Versionen"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 760, height: 460))
        window.minSize = NSSize(width: 680, height: 420)
        window.delegate = self
        window.isReleasedWhenClosed = false
        versionsWindow = window
        AppActivation.present(window)
        if let parent = self.window {
            parent.addChildWindow(window, ordered: .above)
        }
    }

    /// Loads a restored version's literal content into the editor as the new
    /// canonical source. The change becomes a pending edit the user can save.
    private func applyRestoredVersion(_ content: String) {
        bubbleToolbar.dismiss()
        syncEngine.setSource(content)
        updateDocumentEdited()
    }

    // MARK: - Selection and toolbar

    @objc private func previewSelectionDidChange(_ notification: Notification) {
        // Ignore selection changes caused by the engine re-rendering the preview;
        // only genuine user selections drive the bubble toolbar.
        guard !syncEngine.isApplyingProgrammaticEdit else { return }
        let preview = splitView.previewTextView
        let selection = preview.selectedRange()
        updateBubbleToolbar(for: selection)
    }

    /// Moves the source caret to the location in `S` that corresponds to a click
    /// in the preview, scrolls it into view, and focuses the source pane so the
    /// user can keep editing there.
    private func syncPreviewCaretToSource(_ visibleLocation: Int) {
        guard let sourceOffset = syncEngine.currentMap.sourceOffset(forVisibleLocation: visibleLocation) else { return }
        let source = splitView.sourceTextView
        let length = (source.string as NSString).length
        let clamped = min(max(0, sourceOffset), length)
        let caret = NSRange(location: clamped, length: 0)
        source.setSelectedRange(caret)
        source.scrollRangeToVisible(caret)
        bubbleToolbar.dismiss()
        window?.makeFirstResponder(source)
    }

    @objc private func sourceSelectionDidChange(_ notification: Notification) {
        // A selection in the source pane is not a formatting target for the
        // bubble toolbar (which operates on the preview), but if the bubble is
        // visible it should be dismissed so it never points at a stale rect.
        bubbleToolbar.dismiss()
    }

    /// Shows or hides the bubble toolbar based on the preview selection, and
    /// positions it just above the selection rectangle in screen coordinates.
    private func updateBubbleToolbar(for selection: NSRange) {
        let preview = splitView.previewTextView
        guard selection.length > 0, preview.window?.isKeyWindow == true else {
            bubbleToolbar.dismiss()
            return
        }
        guard let screenRect = selectionScreenRect(in: preview, range: selection) else {
            bubbleToolbar.dismiss()
            return
        }
        bubbleToolbar.present(above: screenRect, relativeTo: window)
    }

    /// Computes the on-screen rectangle of `range` within `textView`.
    ///
    /// `firstRect(forCharacterRange:actualRange:)` already returns screen
    /// coordinates, which is exactly what the floating bubble panel needs.
    private func selectionScreenRect(in textView: NSTextView, range: NSRange) -> NSRect? {
        var actual = NSRange(location: 0, length: 0)
        let rect = textView.firstRect(forCharacterRange: range, actualRange: &actual)
        guard rect.width.isFinite, rect.height.isFinite, rect.size != .zero else { return nil }
        return rect
    }

    // MARK: - Commands

    private func apply(_ result: MarkdownCommands.Result) {
        syncEngine.replaceSource(result.source, sourceSelection: result.selectedRange)
    }

    /// Translates the current preview selection into a source range so a
    /// formatting command can operate on the literal string. Returns the source
    /// range and the current source. When the selection cannot be mapped the
    /// whole-document range is used as a safe fallback so a command never
    /// corrupts `S` by acting on a partial marker.
    private func previewSelectionAsSourceRange() -> (source: String, range: NSRange)? {
        let preview = splitView.previewTextView
        let visible = preview.selectedRange()
        guard visible.length > 0 else { return nil }
        let source = syncEngine.source
        guard let stringRange = syncEngine.currentMap.sourceRange(forVisible: visible, in: source) else {
            return nil
        }
        return (source, NSRange(stringRange, in: source))
    }
}

// MARK: - SyncEngineDelegate

extension EditorWindowController: SyncEngineDelegate {
    func syncEngineDidMutateSource(_ engine: SyncEngine, origin: SyncEngineMutationOrigin) {
        updateDocumentEdited()
    }
}

// MARK: - NSWindowDelegate

extension EditorWindowController: NSWindowDelegate {
    /// Intercepts the close request. When the editor is dirty the user is asked
    /// whether to save, discard, or cancel before the window closes.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == versionsWindow {
            return true
        }
        guard isDirty else { return true }

        let alert = NSAlert()
        alert.messageText = "Ungespeicherte \u{00C4}nderungen"
        alert.informativeText =
            "Sollen die \u{00C4}nderungen am Profil gespeichert werden, bevor der Editor geschlossen wird?"
        alert.addButton(withTitle: "Speichern")
        alert.addButton(withTitle: "Verwerfen")
        alert.addButton(withTitle: "Abbrechen")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            // Only allow the close to proceed when the save actually succeeded
            // (no unresolved conflict, no write failure); otherwise keep the
            // window open so the edit is not lost.
            return save()
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    /// When the editor window loses key status the bubble toolbar is hidden so it
    /// never floats over an inactive window.
    func windowDidResignKey(_ notification: Notification) {
        guard let resigning = notification.object as? NSWindow, resigning == window else { return }
        bubbleToolbar.dismiss()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        AppActivation.windowWillClose(closing)
        if closing == versionsWindow {
            window?.removeChildWindow(closing)
            versionsWindow = nil
            return
        }
        bubbleToolbar.dismiss()
        if let versions = versionsWindow {
            versions.close()
            versionsWindow = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        NotificationCenter.default.removeObserver(self)
        EditorWindowController.openControllers[profileID] = nil
    }
}

// MARK: - BubbleToolbarDelegate

extension EditorWindowController: BubbleToolbarDelegate {
    func bubbleToolbar(_ toolbar: BubbleToolbar, didTrigger action: BubbleToolbarAction) {
        guard let (source, range) = previewSelectionAsSourceRange() else { return }
        let result: MarkdownCommands.Result
        switch action {
        case .bold:
            result = MarkdownCommands.bold(source: source, range: range)
        case .italic:
            result = MarkdownCommands.italic(source: source, range: range)
        case .strikethrough:
            result = MarkdownCommands.strikethrough(source: source, range: range)
        case .inlineCode:
            result = MarkdownCommands.inlineCode(source: source, range: range)
        case .heading(let level):
            result = MarkdownCommands.heading(source: source, range: range, level: level)
        case .blockquote:
            result = MarkdownCommands.blockquote(source: source, range: range)
        case .unorderedList:
            result = MarkdownCommands.unorderedList(source: source, range: range)
        case .orderedList:
            result = MarkdownCommands.orderedList(source: source, range: range)
        case .link:
            result = MarkdownCommands.link(source: source, range: range)
        }
        apply(result)
        bubbleToolbar.dismiss()
    }
}

// MARK: - NSToolbarDelegate

extension EditorWindowController: NSToolbarDelegate {
    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case ToolbarItem.save:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Speichern"
            item.toolTip = "\u{00C4}nderungen speichern"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Speichern")
            item.target = self
            item.action = #selector(saveDocument(_:))
            item.isBordered = true
            item.isNavigational = false
            return item
        case ToolbarItem.versions:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Versionen"
            item.toolTip = "Versionsverlauf anzeigen"
            item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "Versionen")
            item.target = self
            item.action = #selector(showVersions(_:))
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarItem.save, .flexibleSpace, ToolbarItem.versions]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarItem.save, ToolbarItem.versions, .flexibleSpace, .space]
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == ToolbarItem.save {
            return isDirty
        }
        return true
    }
}
