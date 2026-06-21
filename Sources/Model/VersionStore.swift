import Foundation

/// A single immutable snapshot of a profile's Markdown content.
///
/// The literal content is stored on disk under the profile's `versions`
/// directory keyed by `id`; this metadata record indexes those files.
struct Version: Identifiable, Sendable, Codable, Hashable {
    let id: UUID
    let createdAt: Date
    var name: String?

    init(id: UUID = UUID(), createdAt: Date = Date(), name: String? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.name = name
    }
}

/// Stores and retrieves immutable version snapshots for a single profile.
///
/// Layout under the profile directory:
///   - `versions/index.json`        ordered list of `Version` metadata
///   - `versions/<version-id>.md`   literal Markdown content per snapshot
///
/// Snapshots are append only. Restoring a version returns its literal content
/// without mutating the store; the caller decides how to apply it.
final class VersionStore {
    /// Directory that contains the profile's `current.md` and `versions/`.
    let profileDirectory: URL

    private let versionsDirectory: URL
    private let indexURL: URL
    private let fileManager: FileManager

    init(profileDirectory: URL, fileManager: FileManager = .default) {
        self.profileDirectory = profileDirectory
        self.versionsDirectory = profileDirectory.appendingPathComponent("versions", isDirectory: true)
        self.indexURL = versionsDirectory.appendingPathComponent("index.json", isDirectory: false)
        self.fileManager = fileManager
    }

    /// Creates a new snapshot of `content` and records it at the front of the
    /// version index (newest first). Returns the created `Version`.
    ///
    /// - Parameters:
    ///   - content: the literal Markdown to capture.
    ///   - name: an optional human-readable label for the snapshot.
    ///   - isAuto: when `true`, the snapshot is suppressed (deduplicated) if its
    ///     content is identical to the most recent version. Automatic snapshots
    ///     taken on every edit would otherwise pile up identical copies. An
    ///     explicit (non-auto) snapshot is always recorded, even if the content
    ///     matches, so deliberate milestones are never silently dropped. When a
    ///     duplicate auto snapshot is skipped, the existing newest version is
    ///     returned so callers still receive a valid reference.
    ///
    /// - Throws: when the snapshot's content file cannot be written. The index is
    ///   never updated in that case, so the store stays consistent and the caller
    ///   learns that no usable snapshot was created rather than receiving a
    ///   metadata record that points at no content.
    @discardableResult
    func snapshot(content: String, name: String? = nil, isAuto: Bool = false) throws -> Version {
        let existing = loadIndex()
        if isAuto, let newest = existing.first, self.content(of: newest) == content {
            return newest
        }

        ensureVersionsDirectory()
        let version = Version(name: name)
        let contentURL = url(for: version)
        // Writing the content file is the durable part of a snapshot. If it
        // fails, propagate the error instead of returning a non-indexed version
        // that would falsely look successful; the index is left untouched.
        try Data(content.utf8).write(to: contentURL, options: .atomic)
        var all = existing
        all.insert(version, at: 0)
        writeIndex(all)
        return version
    }

    /// Returns all known versions, newest first.
    func versions() -> [Version] {
        loadIndex()
    }

    /// Returns the literal Markdown content captured by `version`, or an empty
    /// string if the backing file is missing.
    func content(of version: Version) -> String {
        let contentURL = url(for: version)
        return (try? String(contentsOf: contentURL, encoding: .utf8)) ?? ""
    }

    /// Returns the literal content of `version` so a caller can restore it.
    /// This does not mutate the store; restoration is applied by the caller.
    func restore(_ version: Version) -> String {
        content(of: version)
    }

    /// Assigns a new name to an existing snapshot, or clears it when `name` is
    /// `nil` or empty. Only the metadata index is rewritten; the snapshot's
    /// literal content file is never touched, so renaming cannot corrupt the
    /// captured Markdown. Returns the updated `Version`, or `nil` when no
    /// snapshot with the given id exists.
    @discardableResult
    func rename(_ id: UUID, to name: String?) -> Version? {
        var all = loadIndex()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        all[index].name = (trimmed?.isEmpty == false) ? trimmed : nil
        writeIndex(all)
        return all[index]
    }

    // MARK: - Private

    private func url(for version: Version) -> URL {
        versionsDirectory.appendingPathComponent("\(version.id.uuidString).md", isDirectory: false)
    }

    private func ensureVersionsDirectory() {
        if !fileManager.fileExists(atPath: versionsDirectory.path) {
            try? fileManager.createDirectory(at: versionsDirectory, withIntermediateDirectories: true)
        }
    }

    private func loadIndex() -> [Version] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Version].self, from: data)) ?? []
    }

    private func writeIndex(_ versions: [Version]) {
        ensureVersionsDirectory()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(versions) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
