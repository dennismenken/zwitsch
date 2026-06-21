import AppKit

/// Native AppKit dialogs for the menu bar surface.
///
/// SwiftUI modal presentations (`.alert`, `.confirmationDialog`, `.sheet`)
/// driven from a `MenuBarExtra` `.window` popover are unreliable: presenting one
/// makes the popover resign key and close, which swallows the first interaction
/// and leaves the presentation state stale. Running an `NSAlert` modally instead
/// always works and yields the expected single-interaction behaviour, so every
/// blocking decision in the popover goes through here.
@MainActor
enum MenuDialogs {
    /// Asks whether to activate a profile, which overwrites the canonical file.
    /// Returns `true` when the user confirms.
    static func confirmActivation(profileName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Profil aktivieren"
        alert.informativeText =
            "Das Profil \u{201E}\(profileName)\u{201C} wird aktiviert. Dabei wird die Datei ~/.claude/CLAUDE.md mit dem Inhalt dieses Profils überschrieben."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Aktivieren")
        alert.addButton(withTitle: "Abbrechen")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks whether to permanently delete a profile. Returns `true` on confirm.
    static func confirmDeletion(profileName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Profil löschen"
        alert.informativeText =
            "Das Profil \u{201E}\(profileName)\u{201C} und sein Versionsverlauf werden unwiderruflich entfernt. Die aktive Datei ~/.claude/CLAUDE.md bleibt unverändert."
        alert.alertStyle = .warning
        let deleteButton = alert.addButton(withTitle: "Löschen")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Abbrechen")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Prompts for a new profile name, seeded with the current one. Returns the
    /// trimmed name, or `nil` when cancelled or left empty.
    static func promptRename(currentName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Profil umbenennen"
        alert.informativeText = "Gib einen neuen Namen für das Profil ein."
        alert.addButton(withTitle: "Speichern")
        alert.addButton(withTitle: "Abbrechen")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = currentName
        field.placeholderString = "Name des Profils"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate()
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Shows a simple error with a single dismiss button.
    static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Aktion fehlgeschlagen"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
