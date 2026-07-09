import AppKit

/// Application delegate.
///
/// As an `LSUIElement` menu bar app, the process starts as an accessory without
/// a Dock icon. While real windows are open, `AppActivation` temporarily
/// switches the app to the regular policy so it appears in the Dock. The
/// delegate enforces the initial accessory policy and owns process-wide
/// lifecycle wiring such as the active-file drift watcher.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared library instance used across the menu bar and editor surfaces.
    let library = ProfileLibrary()

    /// Shared settings instance.
    let settings = Settings()

    private var fileWatcher: FileWatcher?

    /// Tracks whether a drift alert is currently presented so watcher events that
    /// fire while the user is deciding do not stack additional alerts.
    private var isPresentingDriftAlert = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the app runs as a background accessory without a Dock icon.
        NSApp.setActivationPolicy(.accessory)

        library.load()
        startDriftWatcherIfEnabled()
    }

    func applicationWillTerminate(_ notification: Notification) {
        fileWatcher?.stop()
        fileWatcher = nil
    }

    /// Starts watching `~/.claude/CLAUDE.md` for external modifications when the
    /// corresponding setting is enabled. On a genuine external change the library
    /// captures the external content as a recovery snapshot and the user is
    /// offered a choice to adopt or discard it.
    func startDriftWatcherIfEnabled() {
        guard settings.watchForDrift else { return }
        let url = library.claudeMdURL
        let watcher = FileWatcher(url: url) {
            // The watcher fires on a background queue; hop to the main actor to
            // touch the observable library safely.
            Task { @MainActor in
                AppDelegate.handleDriftReload()
            }
        }
        watcher.start()
        fileWatcher = watcher
    }

    private static func handleDriftReload() {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.reconcileAndPromptForDrift()
    }

    /// Reconciles an observed file change. App-driven writes are ignored inside
    /// `reconcileExternalChange`; only genuine external drift produces a pending
    /// drift state, which is then surfaced to the user.
    private func reconcileAndPromptForDrift() {
        let driftDetected = library.reconcileExternalChange()
        guard driftDetected, library.pendingDrift != nil, !isPresentingDriftAlert else { return }
        presentDriftAlert()
    }

    /// Presents a modal choice asking the user whether to adopt the external
    /// content into the active profile or discard it (re-writing the app's
    /// version back to the canonical file). The external content has already been
    /// captured as a recovery snapshot, so either choice is reversible.
    private func presentDriftAlert() {
        guard library.pendingDrift != nil else { return }
        isPresentingDriftAlert = true
        defer { isPresentingDriftAlert = false }

        let activeName =
            library.activeProfileID
            .flatMap { id in library.profiles.first(where: { $0.id == id })?.name }
            ?? "aktiven Profil"

        let alert = NSAlert()
        alert.messageText = "Externe \u{00C4}nderung erkannt"
        alert.informativeText =
            "Die Datei ~/.claude/CLAUDE.md wurde au\u{00DF}erhalb der App ge\u{00E4}ndert. Der externe Stand wurde als Wiederherstellungspunkt im Profil \u{201E}\(activeName)\u{201C} gesichert.\n\nM\u{00F6}chtest du den externen Inhalt in das aktive Profil \u{00FC}bernehmen oder verwerfen und den Stand der App wiederherstellen?"
        alert.addButton(withTitle: "\u{00DC}bernehmen")
        alert.addButton(withTitle: "Verwerfen")
        alert.addButton(withTitle: "Sp\u{00E4}ter entscheiden")

        NSApp.activate()
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            adoptDrift()
        case .alertSecondButtonReturn:
            discardDrift()
        default:
            // Leave the pending drift in place; the marker stays visible and the
            // recovery snapshot is already captured.
            break
        }
    }

    private func adoptDrift() {
        do {
            try library.adoptPendingDrift()
        } catch {
            presentReconciliationError()
        }
    }

    private func discardDrift() {
        do {
            try library.discardPendingDrift()
        } catch {
            presentReconciliationError()
        }
    }

    private func presentReconciliationError() {
        let alert = NSAlert()
        alert.messageText = "Aktion fehlgeschlagen"
        alert.informativeText =
            "Die \u{00C4}nderung konnte nicht angewendet werden. Bitte pr\u{00FC}fe die Schreibrechte und den verf\u{00FC}gbaren Speicherplatz."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
