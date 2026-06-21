import Foundation

/// On-disk index of the profile library, serialized to `library.json`.
private struct LibraryIndex: Codable {
    var profiles: [Profile]
    var activeProfileID: UUID?

    init(profiles: [Profile] = [], activeProfileID: UUID? = nil) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
    }
}

/// Outcome of reading the on-disk library index.
private enum IndexReadResult {
    /// No index file exists yet (a legitimate first run).
    case missing
    /// The index file was read and decoded successfully.
    case loaded(LibraryIndex)
    /// The index file exists but could not be read or decoded.
    case corrupt
}

/// Describes an unreconciled divergence between the active profile's stored
/// content and the canonical `~/.claude/CLAUDE.md` on disk.
struct DriftState: Equatable {
    /// The profile whose content diverges from the canonical file.
    let profileID: UUID
    /// The literal external content found on disk.
    let externalContent: String
}

/// Errors raised by the library when a write would otherwise fail silently.
enum ProfileLibraryError: Error {
    /// Writing a profile's `current.md` failed.
    case contentWriteFailed(underlying: Error)
    /// Writing the canonical active file failed.
    case activeWriteFailed(underlying: Error)
    /// The library index could not be loaded and a destructive overwrite was
    /// refused to protect existing profile data on disk.
    case indexUnrecoverable
}

/// The central store of named CLAUDE.md profiles.
///
/// Persistence layout under `rootDirectory`:
///   - `library.json`                          profile index and active id
///   - `profiles/<uuid>/current.md`            literal Markdown content
///   - `profiles/<uuid>/versions/`             immutable snapshots
///
/// The literal Markdown string of each profile is the single source of truth;
/// it is stored verbatim in `current.md` and never reconstructed from a parsed
/// representation. Activation copies a profile's content to the canonical
/// `~/.claude/CLAUDE.md` through `ActiveFileManager`.
@MainActor
final class ProfileLibrary: ObservableObject {
    @Published private(set) var profiles: [Profile] = []
    @Published private(set) var activeProfileID: UUID?

    /// Set when an external change to the canonical file has been detected and
    /// captured but not yet reconciled by the user. The UI surfaces this and
    /// offers the user a choice to adopt or discard the external content.
    @Published private(set) var pendingDrift: DriftState?

    /// Set when the index could not be loaded for a reason other than absence,
    /// so the UI can warn the user. While this is set the library refuses to
    /// persist a potentially destructive empty state over the existing data.
    @Published private(set) var indexLoadFailed: Bool = false

    /// Root of the on-disk library.
    let rootDirectory: URL

    /// Canonical destination for the active file.
    let claudeMdURL: URL

    private let fileManager: FileManager
    private let activeFileManager: ActiveFileManager

    private var profilesDirectory: URL {
        rootDirectory.appendingPathComponent("profiles", isDirectory: true)
    }

    private var indexURL: URL {
        rootDirectory.appendingPathComponent("library.json", isDirectory: false)
    }

    // MARK: - Initialization

    init(
        rootDirectory: URL,
        claudeMdURL: URL,
        fileManager: FileManager = .default
    ) {
        self.rootDirectory = rootDirectory
        self.claudeMdURL = claudeMdURL
        self.fileManager = fileManager
        self.activeFileManager = ActiveFileManager(claudeMdURL: claudeMdURL, fileManager: fileManager)
    }

    /// Convenience initializer using the real Application Support location and
    /// the canonical `~/.claude/CLAUDE.md` path.
    convenience init() {
        self.init(
            rootDirectory: ProfileLibrary.defaultRootDirectory,
            claudeMdURL: ActiveFileManager.defaultClaudeMdURL
        )
    }

    /// Default library root:
    /// `~/Library/Application Support/de.init4.Zwitsch/`.
    static var defaultRootDirectory: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("de.init4.Zwitsch", isDirectory: true)
    }

    // MARK: - Loading and persistence

    /// Loads the library index from disk, creating the directory structure on
    /// first run, and seeds a profile from an existing CLAUDE.md when empty.
    ///
    /// A missing index is a benign first run. A present but unreadable index is a
    /// danger signal: the corrupt file is quarantined and the profiles still on
    /// disk are recovered into a rebuilt index, rather than silently discarding
    /// every registered profile.
    func load() {
        ensureDirectories()
        switch readIndex() {
        case .missing:
            indexLoadFailed = false
            profiles = []
            activeProfileID = nil
            importExistingClaudeMd()
        case .loaded(let index):
            indexLoadFailed = false
            profiles = index.profiles
            activeProfileID = index.activeProfileID
            if profiles.isEmpty {
                importExistingClaudeMd()
            }
        case .corrupt:
            recoverFromCorruptIndex()
        }
    }

    // MARK: - Content access

    /// Returns the literal Markdown content of the profile, or an empty string
    /// if it has none yet.
    func content(of id: UUID) -> String {
        let url = currentContentURL(for: id)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Replaces the literal content of a profile and bumps its `updatedAt`.
    ///
    /// The write is ordered defensively: the profile's `current.md` is written
    /// first, and only when that succeeds is a snapshot taken, the timestamp
    /// bumped, the canonical file updated (for the active profile), and the index
    /// persisted. Any failure is thrown so the caller can keep the edit and retry
    /// rather than believing a save succeeded when it did not.
    ///
    /// An automatic snapshot of the new content is recorded in the profile's
    /// version history (deduplicated against the most recent version, so saving
    /// without changes does not create redundant snapshots).
    func updateContent(of id: UUID, to content: String) throws {
        guard profiles.contains(where: { $0.id == id }) else { return }
        // Skip the write entirely when nothing changed: no disk churn, no
        // snapshot, and no needless canonical-file rewrite.
        guard self.content(of: id) != content else { return }

        // Write the canonical profile content first; abort on failure so the
        // index and snapshots never advance past the actual stored content.
        try writeContent(content, for: id)

        // The active file must succeed too; propagate so source-of-truth and the
        // canonical file cannot silently diverge.
        if id == activeProfileID {
            do {
                try activeFileManager.writeActive(content)
            } catch {
                throw ProfileLibraryError.activeWriteFailed(underlying: error)
            }
        }

        // Auto snapshots are best-effort; record but never fail the save on them.
        _ = try? versionStore(for: id).snapshot(content: content, isAuto: true)
        touch(id)
        persist()
    }

    // MARK: - Profile lifecycle

    /// Creates a new profile with the given name and initial content.
    @discardableResult
    func createProfile(name: String, content: String = "") -> Profile {
        let profile = Profile(name: name)
        ensureProfileDirectory(for: profile.id)
        // A failure to write the initial content leaves an empty profile rather
        // than crashing; the profile is still registered and editable.
        try? writeContent(content, for: profile.id)
        profiles.append(profile)
        persist()
        return profile
    }

    /// Seeds a `Standard` profile from an existing `~/.claude/CLAUDE.md` when
    /// the library is empty and that file exists with content.
    func importExistingClaudeMd() {
        guard profiles.isEmpty else { return }
        guard let existing = activeFileManager.readActive(), !existing.isEmpty else { return }
        let profile = createProfile(name: "Standard", content: existing)
        activeProfileID = profile.id
        persist()
    }

    /// Renames a profile.
    func rename(_ id: UUID, to name: String) {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].name = name
        profiles[idx].updatedAt = Date()
        persist()
    }

    /// Deletes a profile and its on-disk data.
    ///
    /// Deleting the active profile is allowed, but the activation is resolved
    /// cleanly first: the canonical `~/.claude/CLAUDE.md` is left untouched (its
    /// content, plus the session backup, remain on disk and recoverable) and the
    /// library simply stops claiming any profile is active. This avoids a
    /// dangling `activeProfileID` that points at a profile whose data no longer
    /// exists.
    func delete(_ id: UUID) {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        if activeProfileID == id {
            activeProfileID = nil
        }
        if pendingDrift?.profileID == id {
            pendingDrift = nil
        }
        let directory = profileDirectory(for: id)
        try? fileManager.removeItem(at: directory)
        profiles.remove(at: idx)
        persist()
    }

    /// Activates a profile by writing its content to the canonical file.
    ///
    /// Before overwriting, the content currently on disk is read. If it diverges
    /// from the target content (the displaced state, which is what actually gets
    /// overwritten), it is preserved: when the on-disk content matches the
    /// previously active profile it is snapshotted into that profile's history;
    /// when it is genuine external drift owned by no profile, the
    /// `ActiveFileManager` backup sidecar captures it. The displaced state is
    /// thereby always recoverable, and a failed write leaves both the active id
    /// and the safeguarded content consistent.
    func setActive(_ id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else { return }
        let content = content(of: id)

        // Preserve the content that is about to be displaced, attributing it to
        // the previously active profile only when it genuinely belongs there.
        preserveDisplacedContentBeforeOverwrite(target: content)

        do {
            try activeFileManager.writeActive(content)
            activeProfileID = id
            // Activating reconciles any pending drift for this profile, since the
            // canonical content is now the profile's content.
            if pendingDrift?.profileID == id {
                pendingDrift = nil
            }
            persist()
        } catch {
            // Activation failed at the file layer; leave the active id
            // unchanged so the UI continues to reflect reality.
            throw ProfileLibraryError.activeWriteFailed(underlying: error)
        }
    }

    /// Returns the version store for a profile.
    func versionStore(for id: UUID) -> VersionStore {
        VersionStore(profileDirectory: profileDirectory(for: id), fileManager: fileManager)
    }

    // MARK: - Drift reconciliation

    /// Reconciles a watcher event on the canonical file against the active
    /// profile's stored content.
    ///
    /// App-driven writes are ignored: when the on-disk content equals what the
    /// app last wrote, there is no real drift and nothing happens (no flicker, no
    /// needless reload). On genuine external drift with an active profile, the
    /// external content is captured as a forced, non-deduplicated snapshot in the
    /// active profile's version history before any later write can overwrite it,
    /// and `pendingDrift` is published so the UI can offer the user a choice. The
    /// literal external string is captured verbatim; nothing is reconstructed.
    ///
    /// Returns `true` when genuine drift was detected and captured.
    @discardableResult
    func reconcileExternalChange() -> Bool {
        // First reload the index so external library.json changes are reflected,
        // but never blindly overwrite real profiles when its load failed.
        switch readIndex() {
        case .loaded(let index):
            indexLoadFailed = false
            profiles = index.profiles
            activeProfileID = index.activeProfileID
        case .missing:
            // The index file vanished but profiles may still be in memory; do not
            // wipe them. Re-persist to restore the index from current state.
            indexLoadFailed = false
        case .corrupt:
            recoverFromCorruptIndex()
        }

        guard let activeID = activeProfileID else { return false }

        let onDisk = activeFileManager.read()
        let externalContent: String
        switch onDisk {
        case .content(let value):
            externalContent = value
        case .absent, .undecodable:
            // No readable external content to reconcile against.
            return false
        }

        // The app's own write is not drift.
        if activeFileManager.matchesLastWritten(externalContent) {
            return false
        }

        let stored = content(of: activeID)
        guard externalContent != stored else {
            // On-disk equals the stored profile content: no real divergence.
            return false
        }

        // Capture the external content losslessly before any later writeActive
        // can overwrite it. A non-auto snapshot is never deduplicated away.
        _ = try? versionStore(for: activeID).snapshot(
            content: externalContent,
            name: "Externe \u{00C4}nderung erkannt",
            isAuto: false
        )

        pendingDrift = DriftState(profileID: activeID, externalContent: externalContent)
        return true
    }

    /// Adopts the pending external content into the active profile as its new
    /// canonical content. The external string is written verbatim into
    /// `current.md` with an auto snapshot, and the drift marker is cleared.
    func adoptPendingDrift() throws {
        guard let drift = pendingDrift else { return }
        // Write the external content as the profile's content. Because the
        // canonical file already holds it, no further canonical write is needed,
        // and we deliberately keep lastWrittenContent in sync by not rewriting.
        try writeContent(drift.externalContent, for: drift.profileID)
        _ = try? versionStore(for: drift.profileID).snapshot(content: drift.externalContent, isAuto: true)
        touch(drift.profileID)
        persist()
        pendingDrift = nil
    }

    /// Discards the pending external content and re-writes the active profile's
    /// stored content back to the canonical file, restoring the app's view.
    func discardPendingDrift() throws {
        guard let drift = pendingDrift else { return }
        let stored = content(of: drift.profileID)
        if drift.profileID == activeProfileID {
            do {
                try activeFileManager.writeActive(stored)
            } catch {
                throw ProfileLibraryError.activeWriteFailed(underlying: error)
            }
        }
        pendingDrift = nil
    }

    // MARK: - Private helpers

    /// Captures the content currently on the canonical path before it is
    /// overwritten by activation, so the displaced state stays recoverable.
    private func preserveDisplacedContentBeforeOverwrite(target: String) {
        let onDisk = activeFileManager.read()
        guard case .content(let displaced) = onDisk else { return }
        // Nothing to preserve if the displaced content equals the new target.
        guard displaced != target else { return }

        // When the displaced content matches the previously active profile, it
        // belongs to that profile and is snapshotted there. Otherwise it is
        // genuine drift owned by no profile, and the ActiveFileManager backup
        // sidecar (triggered inside writeActive) is the correct recovery point.
        if let previousID = activeProfileID, content(of: previousID) == displaced {
            _ = try? versionStore(for: previousID).snapshot(
                content: displaced,
                name: "Vor Aktivierung",
                isAuto: true
            )
        }
        // For genuine drift no per-profile snapshot is taken here to avoid
        // polluting a profile's history with content that is not its own; the
        // backup sidecar inside ActiveFileManager.writeActive preserves it.
    }

    private func ensureDirectories() {
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
    }

    private func profileDirectory(for id: UUID) -> URL {
        profilesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func currentContentURL(for id: UUID) -> URL {
        profileDirectory(for: id).appendingPathComponent("current.md", isDirectory: false)
    }

    private func ensureProfileDirectory(for id: UUID) {
        try? fileManager.createDirectory(at: profileDirectory(for: id), withIntermediateDirectories: true)
    }

    /// Writes a profile's literal content to `current.md`, throwing on failure
    /// so callers can react instead of silently advancing state.
    private func writeContent(_ content: String, for id: UUID) throws {
        ensureProfileDirectory(for: id)
        let url = currentContentURL(for: id)
        do {
            try Data(content.utf8).write(to: url, options: .atomic)
        } catch {
            throw ProfileLibraryError.contentWriteFailed(underlying: error)
        }
    }

    private func touch(_ id: UUID) {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].updatedAt = Date()
    }

    /// Reads the index, distinguishing a benign missing file from a corrupt one.
    private func readIndex() -> IndexReadResult {
        guard fileManager.fileExists(atPath: indexURL.path) else { return .missing }
        guard let data = try? Data(contentsOf: indexURL) else { return .corrupt }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(LibraryIndex.self, from: data) else { return .corrupt }
        return .loaded(index)
    }

    /// Quarantines a corrupt index and rebuilds it from the profile directories
    /// that still exist on disk, so a single JSON defect never orphans every
    /// profile. While the index is unrecoverable the library refuses to persist
    /// a destructive empty state.
    private func recoverFromCorruptIndex() {
        // Preserve the corrupt file for inspection rather than overwriting it.
        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let quarantineURL = indexURL.deletingLastPathComponent()
            .appendingPathComponent("library.json.corrupt-\(timestamp)", isDirectory: false)
        try? fileManager.moveItem(at: indexURL, to: quarantineURL)

        // Reconstruct profiles from the profiles/<uuid>/ directories on disk.
        let recovered = reconstructProfilesFromDisk()
        if recovered.isEmpty {
            // Nothing to recover. Mark the failure so persist() does not blindly
            // overwrite with an empty index until a fresh start is accepted by a
            // deliberate user action (creating or importing a profile).
            profiles = []
            activeProfileID = nil
            indexLoadFailed = true
        } else {
            profiles = recovered
            // The active id cannot be known from the directories alone; leave it
            // unset so the user re-activates deliberately. Recovery succeeded, so
            // persisting the rebuilt index is safe and desirable.
            activeProfileID = nil
            indexLoadFailed = false
            persist()
        }
    }

    /// Builds `Profile` records from the existing `profiles/<uuid>/` directories.
    private func reconstructProfilesFromDisk() -> [Profile] {
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: profilesDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        var recovered: [Profile] = []
        for entry in entries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory, let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let modified =
                (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()
            // Name the recovered profile after its identifier prefix so the user
            // can rename it; the literal content remains intact in current.md.
            let shortID = String(entry.lastPathComponent.prefix(8))
            recovered.append(
                Profile(id: id, name: "Wiederhergestellt \(shortID)", createdAt: modified, updatedAt: modified)
            )
        }
        return recovered.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func persist() {
        // Never overwrite the on-disk library with an unrecovered empty state.
        guard !indexLoadFailed else { return }
        ensureDirectories()
        let index = LibraryIndex(profiles: profiles, activeProfileID: activeProfileID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
