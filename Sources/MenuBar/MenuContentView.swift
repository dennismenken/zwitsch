import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The content of the menu bar popover.
///
/// Lists the available profiles, lets the user filter, activate, edit, rename,
/// inspect versions, and delete them, and reach the creation, import, settings,
/// and quit actions through the footer. The view observes the `ProfileLibrary`
/// and `Settings` so it always reflects the current state.
///
/// Blocking decisions (activate, delete, rename, errors) and the larger panels
/// (settings, version history) are presented through AppKit (`MenuDialogs`,
/// `PanelWindowController`) rather than SwiftUI sheets or alerts, because those
/// do not present reliably from a `MenuBarExtra` popover.
struct MenuContentView: View {
    @ObservedObject var library: ProfileLibrary
    @ObservedObject var settings: Settings

    /// Text typed into the search field; filters the profile list by name.
    @State private var searchText: String = ""

    /// Drives the inline "new profile" name entry in the footer.
    @State private var newProfileName: String = ""
    @State private var isAddingProfile: Bool = false

    /// Transient confirmation shown inline after a profile was activated, so the
    /// user gets clear feedback while the popover stays open. Cleared on a timer.
    @State private var activationFeedback: String?

    /// Maximum number of profile rows shown before the list turns into a scroll
    /// area. Below this the list grows to fit its content exactly.
    private static let maxVisibleRows = 5

    /// Measured height of one profile row including its divider. Drives the list
    /// height so it expands with the content up to `maxVisibleRows` rows and only
    /// then scrolls. Measured at runtime so it stays correct under different font
    /// sizes; the initial value is just a close starting estimate.
    @State private var rowUnitHeight: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            if library.pendingDrift != nil {
                driftBanner
                Divider()
            }

            if let activationFeedback {
                activationBanner(activationFeedback)
                Divider()
            }

            if library.profiles.isEmpty {
                emptyState
            } else if filteredProfiles.isEmpty {
                noMatchState
            } else {
                profileList
            }

            Divider()

            footer
        }
        .frame(width: 360)
        .task(id: activationFeedback) {
            guard activationFeedback != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            activationFeedback = nil
        }
    }

    // MARK: - Banners

    /// A prominent hint shown when the canonical file was changed externally and
    /// the change has not yet been reconciled. Adopting writes the external
    /// content into the active profile; discarding restores the app's version.
    private var driftBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Externe \u{00C4}nderung erkannt")
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(
                "~/.claude/CLAUDE.md wurde au\u{00DF}erhalb der App ge\u{00E4}ndert. Der externe Stand wurde als Wiederherstellungspunkt gesichert."
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("\u{00DC}bernehmen") {
                    adoptDrift()
                }
                .controlSize(.small)
                Button("Verwerfen") {
                    discardDrift()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activationBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.10))
    }

    // MARK: - Derived state

    /// Profiles matching the current search text, case-insensitive. An empty
    /// query returns every profile in its stored order.
    private var filteredProfiles: [Profile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return library.profiles }
        return library.profiles.filter {
            $0.name.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "switch.2")
                    .foregroundStyle(.secondary)
                Text("Zwitsch")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }

            searchField
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 12))
            TextField("Profile durchsuchen", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Suche leeren")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Noch keine Profile vorhanden.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button("Profil aus bestehender CLAUDE.md anlegen") {
                library.importExistingClaudeMd()
            }
            .buttonStyle(.link)
        }
        .padding(12)
    }

    private var noMatchState: some View {
        Text("Keine Profile passen zur Suche.")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(12)
    }

    private var profileList: some View {
        let count = filteredProfiles.count
        let visibleRows = min(count, Self.maxVisibleRows)
        let listHeight = CGFloat(visibleRows) * rowUnitHeight
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(filteredProfiles.enumerated()), id: \.element.id) { index, profile in
                    VStack(spacing: 0) {
                        ProfileRowView(
                            profile: profile,
                            isActive: profile.id == library.activeProfileID,
                            onActivate: { requestActivation(of: profile) },
                            onEdit: {
                                EditorWindowController.show(profileID: profile.id, library: library, settings: settings)
                            },
                            onRename: { beginRename(profile) },
                            onShowVersions: { showVersions(for: profile) },
                            onDelete: { requestDeletion(of: profile) }
                        )
                        Divider()
                    }
                    // Measure the first row to derive the per-row unit height that
                    // sizes the list. Only the first row reports, so the value is
                    // stable and the lazy stack stays lazy.
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        if index == 0, newHeight > 0 {
                            rowUnitHeight = newHeight
                        }
                    }
                }
            }
        }
        .frame(height: listHeight)
        // When everything fits there is nothing to scroll; disabling avoids a
        // pointless rubber-band on the fully visible list.
        .scrollDisabled(count <= Self.maxVisibleRows)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isAddingProfile {
                newProfileEntry
            }

            HStack(spacing: 8) {
                Button {
                    if isAddingProfile {
                        commitNewProfile()
                    } else {
                        isAddingProfile = true
                    }
                } label: {
                    Label("Neues Profil", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Ein leeres Profil anlegen")

                Button {
                    importProfile()
                } label: {
                    Label("Importieren", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderless)
                .help("Eine vorhandene Markdown-Datei als Profil importieren")

                Spacer()

                Button {
                    showSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Einstellungen")

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("q")
                .help("Beenden")
            }
        }
        .padding(12)
    }

    private var newProfileEntry: some View {
        HStack(spacing: 8) {
            TextField("Name des Profils", text: $newProfileName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitNewProfile() }
            Button("Anlegen") {
                commitNewProfile()
            }
            .disabled(trimmedNewProfileName.isEmpty)
            Button("Abbrechen") {
                cancelNewProfile()
            }
        }
    }

    // MARK: - Actions

    private var trimmedNewProfileName: String {
        newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commitNewProfile() {
        let name = trimmedNewProfileName
        guard !name.isEmpty else { return }
        library.createProfile(name: name)
        cancelNewProfile()
    }

    private func cancelNewProfile() {
        newProfileName = ""
        isAddingProfile = false
    }

    private func beginRename(_ profile: Profile) {
        guard let newName = MenuDialogs.promptRename(currentName: profile.name) else { return }
        library.rename(profile.id, to: newName)
    }

    private func requestDeletion(of profile: Profile) {
        guard MenuDialogs.confirmDeletion(profileName: profile.name) else { return }
        library.delete(profile.id)
    }

    /// Routes an activation request through a confirmation when the
    /// `confirmActivation` setting is enabled, otherwise activates directly.
    private func requestActivation(of profile: Profile) {
        if settings.confirmActivation {
            guard MenuDialogs.confirmActivation(profileName: profile.name) else { return }
        }
        activate(profile)
    }

    /// Activates a profile, surfacing any file-layer failure to the user and
    /// showing a brief inline confirmation on success.
    private func activate(_ profile: Profile) {
        do {
            try library.setActive(profile.id)
            activationFeedback = "\u{201E}\(profile.name)\u{201C} ist jetzt aktiv"
        } catch {
            MenuDialogs.showError(
                "Das Profil konnte nicht aktiviert werden. Bitte pr\u{00FC}fe die Schreibrechte f\u{00FC}r ~/.claude/CLAUDE.md und den verf\u{00FC}gbaren Speicherplatz."
            )
        }
    }

    private func showVersions(for profile: Profile) {
        let id = "versions-\(profile.id.uuidString)"
        PanelWindowController.show(
            id: id,
            title: "Versionen \u{2013} \(profile.name)",
            size: NSSize(width: 780, height: 500),
            minSize: NSSize(width: 700, height: 460)
        ) {
            AnyView(
                VersionHistorySheet(profileID: profile.id, library: library) {
                    PanelWindowController.close(id: id)
                }
            )
        }
    }

    private func showSettings() {
        PanelWindowController.show(
            id: "settings",
            title: "Einstellungen",
            size: NSSize(width: 360, height: 340),
            minSize: NSSize(width: 360, height: 300)
        ) {
            AnyView(
                SettingsSheet(settings: settings) {
                    PanelWindowController.close(id: "settings")
                }
            )
        }
    }

    private func adoptDrift() {
        do {
            try library.adoptPendingDrift()
        } catch {
            MenuDialogs.showError(
                "Der externe Inhalt konnte nicht \u{00FC}bernommen werden. Bitte pr\u{00FC}fe die Schreibrechte und den verf\u{00FC}gbaren Speicherplatz."
            )
        }
    }

    private func discardDrift() {
        do {
            try library.discardPendingDrift()
        } catch {
            MenuDialogs.showError(
                "Der Stand der App konnte nicht wiederhergestellt werden. Bitte pr\u{00FC}fe die Schreibrechte f\u{00FC}r ~/.claude/CLAUDE.md."
            )
        }
    }

    /// Presents an open panel for a single Markdown file and imports it as a new
    /// profile named after the file (without extension). The literal file
    /// content is preserved verbatim as the profile's source.
    private func importProfile() {
        let panel = NSOpenPanel()
        panel.title = "CLAUDE.md importieren"
        panel.prompt = "Importieren"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = MenuContentView.importableContentTypes

        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Distinguish a genuine read failure from a non-UTF-8 file so the user
        // gets an explicit explanation instead of nothing happening.
        guard let data = try? Data(contentsOf: url) else {
            MenuDialogs.showError(
                "Die Datei konnte nicht gelesen werden. Bitte pr\u{00FC}fe, ob sie existiert und lesbar ist.")
            return
        }
        guard let content = String(data: data, encoding: .utf8) else {
            MenuDialogs.showError(
                "Die Datei ist nicht als UTF-8 kodiert und kann nicht importiert werden. Bitte konvertiere sie nach UTF-8 und versuche es erneut."
            )
            return
        }

        let baseName = url.deletingPathExtension().lastPathComponent
        let name = baseName.isEmpty ? "Importiertes Profil" : baseName
        library.createProfile(name: name, content: content)
    }

    /// Content types accepted by the import panel: Markdown plus plain text as a
    /// pragmatic fallback for `.md` files not recognized as a dedicated type.
    private static var importableContentTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        if let markdown = UTType(filenameExtension: "md") {
            types.insert(markdown, at: 0)
        }
        return types
    }
}
