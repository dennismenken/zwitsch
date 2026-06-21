import SwiftUI

/// Mode for the detail pane on the right of the version history.
private enum DetailMode: Hashable {
    /// Shows the literal Markdown captured by the selected snapshot.
    case content
    /// Shows a line diff between the current profile content and the snapshot.
    case diff
}

/// Describes how a restore action is labeled and performed for a given host of
/// the version history. The menu variant writes the restored content straight
/// back into the library; the editor variant loads it into the editor as a
/// pending edit.
struct VersionRestoreBehavior {
    /// Label of the per-snapshot restore button (German UI text).
    let restoreLabel: String

    /// Tooltip shown on the restore button.
    let restoreHelp: String

    /// Performs the restore for the snapshot whose literal content is `content`.
    /// Throws when the restore could not be persisted, so the host can surface a
    /// failure instead of pretending it succeeded.
    let restore: (_ content: String) throws -> Void
}

/// The shared master/detail body of the version history.
///
/// Left: a list of snapshots (newest first) with timestamp and either the user
/// given name or a clear "automatic snapshot" marker. Right: a preview of the
/// selected snapshot, switchable between the captured content and a line diff
/// against the current profile content. Actions: restore (behavior supplied by
/// the host), create a named snapshot of the current content, and rename an
/// existing snapshot.
///
/// The view owns no model truth: it reads snapshots and current content through
/// the supplied `ProfileLibrary` and reloads after any mutating action so the
/// list always reflects the store on disk.
struct VersionHistoryContent: View {
    let profileID: UUID
    @ObservedObject var library: ProfileLibrary

    /// Supplies the content to diff snapshots against and to capture when the
    /// user creates a named snapshot. For the menu variant this is the profile's
    /// persisted content; for the editor variant it is the live editor source so
    /// the diff reflects unsaved edits.
    let currentContentProvider: () -> String

    let restoreBehavior: VersionRestoreBehavior

    @State private var versions: [Version] = []
    @State private var selection: Version?
    @State private var detailMode: DetailMode = .content

    /// Drives the "create named snapshot" sheet.
    @State private var isCreatingSnapshot: Bool = false

    /// Snapshot pending rename, with the working name buffer in the sheet.
    @State private var renameTarget: Version?

    /// A user-facing error message shown when a snapshot or restore could not be
    /// completed, so a failed operation is never reported as success.
    @State private var errorMessage: String?

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
            detail
                .frame(minWidth: 360, maxWidth: .infinity)
        }
        .frame(minWidth: 680, minHeight: 420)
        .onAppear(perform: reload)
        .sheet(isPresented: $isCreatingSnapshot) {
            NameSnapshotSheet(
                title: "Benannten Snapshot anlegen",
                initialName: "",
                requiresName: true,
                onCommit: { name in
                    createNamedSnapshot(named: name)
                    isCreatingSnapshot = false
                },
                onCancel: { isCreatingSnapshot = false }
            )
        }
        .sheet(item: $renameTarget) { version in
            NameSnapshotSheet(
                title: "Snapshot umbenennen",
                initialName: version.name ?? "",
                requiresName: false,
                onCommit: { name in
                    rename(version, to: name)
                    renameTarget = nil
                },
                onCancel: { renameTarget = nil }
            )
        }
        .alert(
            "Aktion fehlgeschlagen",
            isPresented: errorAlertBinding,
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { message in
            Text(message)
        }
    }

    /// Bridges the optional `errorMessage` to the boolean the alert expects.
    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { presented in
                if !presented { errorMessage = nil }
            }
        )
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Versionsverlauf")
                    .font(.headline)
                Spacer()
                Button {
                    isCreatingSnapshot = true
                } label: {
                    Image(systemName: "camera")
                }
                .buttonStyle(.borderless)
                .help("Benannten Snapshot des aktuellen Standes anlegen")
            }
            .padding(12)

            Divider()

            if versions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keine Versionen vorhanden.")
                        .foregroundStyle(.secondary)
                    Text("Lege einen benannten Snapshot an, um den aktuellen Stand festzuhalten.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                Spacer()
            } else {
                List(selection: $selection) {
                    ForEach(versions) { version in
                        VersionRow(version: version, isNewest: version.id == versions.first?.id)
                            .tag(version)
                            .contextMenu {
                                rowMenu(for: version)
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private func rowMenu(for version: Version) -> some View {
        Button {
            performRestore(of: version)
        } label: {
            Label(restoreBehavior.restoreLabel, systemImage: "arrow.uturn.backward")
        }
        Button {
            renameTarget = version
        } label: {
            Label("Umbenennen", systemImage: "pencil")
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let version = selection {
            VStack(alignment: .leading, spacing: 0) {
                detailHeader(for: version)
                Divider()
                detailBody(for: version)
            }
        } else {
            VStack {
                Spacer()
                Text("Wähle links eine Version aus, um sie anzusehen oder zu vergleichen.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(for version: Version) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName(for: version))
                        .font(.system(size: 13, weight: .semibold))
                    Text(version.createdAt.formatted(date: .abbreviated, time: .standard))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    performRestore(of: version)
                } label: {
                    Label(restoreBehavior.restoreLabel, systemImage: "arrow.uturn.backward")
                }
                .help(restoreBehavior.restoreHelp)
                Button {
                    renameTarget = version
                } label: {
                    Label("Umbenennen", systemImage: "pencil")
                }
                .help("Diesen Snapshot benennen oder umbenennen")
            }

            Picker("Ansicht", selection: $detailMode) {
                Text("Inhalt").tag(DetailMode.content)
                Text("Vergleich").tag(DetailMode.diff)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 240)
        }
        .padding(12)
    }

    @ViewBuilder
    private func detailBody(for version: Version) -> some View {
        let snapshotContent = library.versionStore(for: profileID).content(of: version)
        switch detailMode {
        case .content:
            ScrollView {
                Text(snapshotContent.isEmpty ? "(leerer Inhalt)" : snapshotContent)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        case .diff:
            VStack(alignment: .leading, spacing: 0) {
                Text("Vergleich: aktueller Stand gegen diesen Snapshot")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                DiffView(oldText: snapshotContent, newText: currentContentProvider())
            }
        }
    }

    // MARK: - Helpers

    private func displayName(for version: Version) -> String {
        if let name = version.name, !name.isEmpty {
            return name
        }
        return "Automatischer Snapshot"
    }

    /// Restores a snapshot through the host's restore behavior, surfacing any
    /// failure rather than reporting a false success.
    private func performRestore(of version: Version) {
        let content = library.versionStore(for: profileID).content(of: version)
        do {
            try restoreBehavior.restore(content)
            reload()
        } catch {
            errorMessage =
                "Der Stand konnte nicht wiederhergestellt werden. Bitte pr\u{00FC}fe den verf\u{00FC}gbaren Speicherplatz und die Schreibrechte."
        }
    }

    private func reload() {
        let store = library.versionStore(for: profileID)
        versions = store.versions()
        // Keep the selection valid across reloads; fall back to the newest
        // snapshot so the detail pane is never left pointing at a stale id.
        if let current = selection, versions.contains(where: { $0.id == current.id }) {
            selection = versions.first(where: { $0.id == current.id })
        } else {
            selection = versions.first
        }
    }

    private func createNamedSnapshot(named name: String) {
        let store = library.versionStore(for: profileID)
        do {
            let created = try store.snapshot(content: currentContentProvider(), name: name)
            reload()
            selection = versions.first(where: { $0.id == created.id }) ?? versions.first
        } catch {
            // The snapshot's content file could not be written; report it rather
            // than silently selecting an unrelated version.
            errorMessage =
                "Der benannte Snapshot konnte nicht angelegt werden. Bitte pr\u{00FC}fe den verf\u{00FC}gbaren Speicherplatz und die Schreibrechte."
        }
    }

    private func rename(_ version: Version, to name: String) {
        let store = library.versionStore(for: profileID)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        store.rename(version.id, to: trimmed.isEmpty ? nil : trimmed)
        reload()
    }
}

/// A single snapshot row in the version list.
private struct VersionRow: View {
    let version: Version
    let isNewest: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: hasName ? "bookmark.fill" : "clock")
                .font(.system(size: 11))
                .foregroundStyle(hasName ? Color.accentColor : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(hasName ? (version.name ?? "") : "Automatischer Snapshot")
                        .font(.system(size: 13, weight: hasName ? .medium : .regular))
                        .foregroundStyle(hasName ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    if isNewest {
                        Text("aktuellster")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(Color.secondary.opacity(0.15))
                            )
                    }
                }
                Text(version.createdAt.formatted(date: .abbreviated, time: .standard))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private var hasName: Bool {
        if let name = version.name { return !name.isEmpty }
        return false
    }
}

/// A modal sheet that collects a snapshot name.
///
/// Used both for creating a named snapshot (where a name is required) and for
/// renaming an existing snapshot (where an empty name is allowed and clears the
/// label, turning the snapshot back into an unnamed one).
private struct NameSnapshotSheet: View {
    let title: String
    let initialName: String
    let requiresName: Bool
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCommit: Bool {
        requiresName ? !trimmedName.isEmpty : true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            TextField("Name des Snapshots", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)

            if !requiresName {
                Text("Leer lassen, um die Benennung zu entfernen.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Speichern", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCommit)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { name = initialName }
    }

    private func commit() {
        guard canCommit else { return }
        onCommit(trimmedName)
    }
}
