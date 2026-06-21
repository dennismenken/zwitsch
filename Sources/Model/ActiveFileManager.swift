import Foundation

/// Outcome of reading the active file, distinguishing absence from a present but
/// undecodable file so callers never confuse "no file" with "unreadable file".
enum ActiveFileRead: Equatable {
    /// No file exists at the canonical path.
    case absent
    /// A file exists and decoded as UTF-8.
    case content(String)
    /// A file exists but could not be decoded as UTF-8.
    case undecodable
}

/// Manages the active CLAUDE.md file at `~/.claude/CLAUDE.md`.
///
/// Activation writes the chosen profile content to the canonical path using an
/// atomic replacement: the content is first written to a temporary file in the
/// same directory and then swapped into place via
/// `FileManager.replaceItemAt`, so the destination is never observed in a
/// half written state.
///
/// Backup policy: before every overwrite the manager compares the content
/// currently on disk against the content it itself last wrote. When the on-disk
/// content is unknown to the manager (the original pre-existing file, or any
/// content written by an external process such as `claude` itself), it is
/// preserved verbatim into a timestamped `CLAUDE.md.backup-<timestamp>` sidecar
/// before being overwritten. Identical app-driven follow-up writes are skipped,
/// so no redundant copies accumulate, but no unknown on-disk state is ever lost.
final class ActiveFileManager {
    /// Canonical destination for the active CLAUDE.md.
    let claudeMdURL: URL

    private let fileManager: FileManager

    /// The exact content the app last wrote to the canonical file. Used to tell
    /// an app-driven write apart from genuine external drift, both for backup
    /// decisions and for suppressing self-triggered drift reloads. Guarded by
    /// `backupLock`.
    private var lastWrittenContent: String?
    private let backupLock = NSLock()

    init(
        claudeMdURL: URL = ActiveFileManager.defaultClaudeMdURL,
        fileManager: FileManager = .default
    ) {
        self.claudeMdURL = claudeMdURL
        self.fileManager = fileManager
    }

    /// The default location of the active CLAUDE.md in the user's home folder.
    static var defaultClaudeMdURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return
            home
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("CLAUDE.md", isDirectory: false)
    }

    /// Returns the current content of the active file, or `nil` if it does not
    /// exist or cannot be read as UTF-8.
    ///
    /// Callers that must distinguish "absent" from "present but undecodable"
    /// should use ``read()`` instead.
    func readActive() -> String? {
        if case .content(let value) = read() {
            return value
        }
        return nil
    }

    /// Reads the active file, distinguishing absence from a present but
    /// undecodable file.
    func read() -> ActiveFileRead {
        guard fileManager.fileExists(atPath: claudeMdURL.path) else { return .absent }
        guard let data = try? Data(contentsOf: claudeMdURL) else { return .undecodable }
        guard let string = String(data: data, encoding: .utf8) else { return .undecodable }
        return .content(string)
    }

    /// The content the app last wrote to the canonical file, if any. A drift
    /// handler can compare the on-disk content against this to decide whether a
    /// watcher event reflects a genuine external change or the app's own write.
    func lastWrittenSnapshot() -> String? {
        backupLock.lock()
        defer { backupLock.unlock() }
        return lastWrittenContent
    }

    /// Returns `true` when `onDiskContent` equals the content the app last wrote,
    /// i.e. the on-disk state is the app's own and not external drift.
    func matchesLastWritten(_ onDiskContent: String) -> Bool {
        backupLock.lock()
        defer { backupLock.unlock() }
        return lastWrittenContent == onDiskContent
    }

    /// Atomically writes `content` to the active CLAUDE.md.
    ///
    /// Steps:
    ///   1. Ensure the destination directory exists.
    ///   2. Back up the existing file if its content is unknown to the app.
    ///   3. Write the new content to a sibling temporary file.
    ///   4. Replace the destination with the temporary file atomically.
    ///   5. Record the written content so later writes can tell their own
    ///      output apart from external drift.
    func writeActive(_ content: String) throws {
        let directory = claudeMdURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        try backupExistingFileIfNeeded()

        let temporaryURL = directory.appendingPathComponent(
            ".CLAUDE.md.\(UUID().uuidString).tmp",
            isDirectory: false
        )
        let data = Data(content.utf8)
        try data.write(to: temporaryURL, options: .atomic)

        if fileManager.fileExists(atPath: claudeMdURL.path) {
            _ = try fileManager.replaceItemAt(claudeMdURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: claudeMdURL)
        }

        backupLock.lock()
        lastWrittenContent = content
        backupLock.unlock()
    }

    /// Returns the URL of the most recently created session backup, if any.
    ///
    /// The newest backup is selected by file modification date rather than by
    /// name, so a system clock that was set backwards (NTP correction, manual
    /// change) cannot cause an older backup to be reported as the newest. The
    /// name-based UTC timestamp remains only for human readability.
    func latestBackupURL() -> URL? {
        let directory = claudeMdURL.deletingLastPathComponent()
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey]
            )
        else {
            return nil
        }
        let prefix = "\(claudeMdURL.lastPathComponent).backup-"
        let backups = entries.filter { $0.lastPathComponent.hasPrefix(prefix) }
        guard !backups.isEmpty else { return nil }

        func modificationDate(of url: URL) -> Date {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            return values?.contentModificationDate ?? values?.creationDate ?? .distantPast
        }

        return backups.max { lhs, rhs in
            let lhsDate = modificationDate(of: lhs)
            let rhsDate = modificationDate(of: rhs)
            if lhsDate == rhsDate {
                // Identical timestamps fall back to the lexicographic name so the
                // result stays deterministic.
                return lhs.lastPathComponent < rhs.lastPathComponent
            }
            return lhsDate < rhsDate
        }
    }

    // MARK: - Private

    /// Backs up the existing file before an overwrite whenever its on-disk
    /// content is unknown to the app.
    ///
    /// The original user content, and any content written by an external process
    /// after the app last wrote, are states the app cannot otherwise recover, so
    /// each such unknown state is preserved into a timestamped sidecar before it
    /// is overwritten. Identical app-driven follow-up writes are skipped, so no
    /// redundant copies accumulate.
    private func backupExistingFileIfNeeded() throws {
        backupLock.lock()
        defer { backupLock.unlock() }

        guard fileManager.fileExists(atPath: claudeMdURL.path) else { return }

        // Read the bytes directly so an undecodable file is still backed up
        // verbatim rather than skipped.
        let onDiskData = try? Data(contentsOf: claudeMdURL)
        let onDiskString = onDiskData.flatMap { String(data: $0, encoding: .utf8) }

        // Skip the backup only when the on-disk content is exactly what the app
        // last wrote. Any other state (the original file, or external drift) is
        // unknown and must be preserved.
        if let onDiskString, let lastWrittenContent, onDiskString == lastWrittenContent {
            return
        }

        let directory = claudeMdURL.deletingLastPathComponent()
        let backupURL = directory.appendingPathComponent(
            "\(claudeMdURL.lastPathComponent).backup-\(Self.backupTimestamp())",
            isDirectory: false
        )
        // A timestamp collision is theoretically possible; remove any stale file
        // at the exact path before copying so the copy never fails on an already
        // existing destination.
        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        try fileManager.copyItem(at: claudeMdURL, to: backupURL)
    }

    /// A sortable, filesystem-safe timestamp for backup file names.
    private static func backupTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }
}

/// Errors raised while writing the active file.
enum ActiveFileError: Error {
    case encodingFailed
}
