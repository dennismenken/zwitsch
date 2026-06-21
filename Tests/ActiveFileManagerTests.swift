import Foundation
import Testing

@testable import Zwitsch

/// Focused tests for ``ActiveFileManager``.
///
/// Every test points the manager at a per-test temporary `CLAUDE.md` URL so the
/// user's real `~/.claude/CLAUDE.md` is never touched. The temporary tree is
/// removed after each test. Only the public API of `ActiveFileManager` is used:
/// `writeActive(_:)`, `readActive()` and `latestBackupURL()`.
struct ActiveFileManagerTests {
    /// Creates a unique temporary directory, runs `body` with it, then removes it.
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ActiveFileManagerTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

    /// Lists the timestamped session backups sitting next to `claudeMd`.
    private func backupURLs(besideClaudeMd claudeMd: URL) throws -> [URL] {
        let directory = claudeMd.deletingLastPathComponent()
        let prefix = "\(claudeMd.lastPathComponent).backup-"
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        return
            entries
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Writing and reading

    /// A write to a brand new path creates the file with exactly the given
    /// content and, because nothing existed before, produces no backup.
    @Test
    func writesToFreshPathWithoutBackup() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            try manager.writeActive("erste Fassung")

            #expect(manager.readActive() == "erste Fassung")
            #expect(FileManager.default.fileExists(atPath: claudeMd.path))
            #expect(manager.latestBackupURL() == nil)
            #expect(try backupURLs(besideClaudeMd: claudeMd).isEmpty)
        }
    }

    /// `readActive()` returns `nil` for a destination that has never been
    /// written, rather than throwing or surfacing an empty string.
    @Test
    func readsNilWhenNoFileExists() {
        withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            #expect(manager.readActive() == nil)
            #expect(manager.latestBackupURL() == nil)
        }
    }

    /// Content with multibyte UTF-8 characters round-trips byte for byte. This
    /// guards the canonical string against silent corruption.
    @Test
    func preservesUnicodeContentExactly() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            let content = "Grüße über Umläufe, scharfes ß und ein Emoji \u{1F600}\nZeile zwei.\n"
            try manager.writeActive(content)

            #expect(manager.readActive() == content)
        }
    }

    // MARK: - Directory creation

    /// A missing parent directory chain is created on demand so activation never
    /// fails merely because `~/.claude` does not exist yet.
    @Test
    func createsMissingIntermediateDirectories() throws {
        try withTemporaryDirectory { root in
            let claudeMd =
                root
                .appendingPathComponent("a", isDirectory: true)
                .appendingPathComponent("b", isDirectory: true)
                .appendingPathComponent(".claude", isDirectory: true)
                .appendingPathComponent("CLAUDE.md", isDirectory: false)
            let directory = claudeMd.deletingLastPathComponent()
            #expect(!FileManager.default.fileExists(atPath: directory.path))

            let manager = ActiveFileManager(claudeMdURL: claudeMd)
            try manager.writeActive("Inhalt")

            var isDirectory: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
            #expect(manager.readActive() == "Inhalt")
        }
    }

    // MARK: - Backups

    /// The first overwrite of a pre-existing file captures the original,
    /// untracked content into a single timestamped session backup. The backup
    /// holds the prior content verbatim while the active file holds the new one.
    @Test
    func firstOverwriteBacksUpPreExistingContent() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            // A file that already exists on disk before any manager touches it.
            try "ursprünglicher Inhalt".write(to: claudeMd, atomically: true, encoding: .utf8)

            let manager = ActiveFileManager(claudeMdURL: claudeMd)
            try manager.writeActive("neuer Inhalt")

            #expect(manager.readActive() == "neuer Inhalt")

            let backupURL = try #require(manager.latestBackupURL())
            #expect(backupURL.lastPathComponent.hasPrefix("CLAUDE.md.backup-"))
            #expect(try String(contentsOf: backupURL, encoding: .utf8) == "ursprünglicher Inhalt")
            #expect(try backupURLs(besideClaudeMd: claudeMd).count == 1)
        }
    }

    /// App-driven follow-up writes of the manager's own content create no
    /// backups: once the manager knows what is on disk (it wrote it), there is no
    /// unknown state to preserve, so no redundant sidecars accumulate. Only the
    /// original pre-existing content, unknown to the manager, is backed up.
    @Test
    func appDrivenFollowUpWritesDoNotAccumulateBackups() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            // A pre-existing file the manager did not write: its content is
            // unknown and must be preserved on the first overwrite.
            try "original".write(to: claudeMd, atomically: true, encoding: .utf8)

            let manager = ActiveFileManager(claudeMdURL: claudeMd)
            try manager.writeActive("v1")  // backs up "original"
            let firstBackup = try #require(manager.latestBackupURL())
            #expect(try String(contentsOf: firstBackup, encoding: .utf8) == "original")

            // Every later state is app-written, so the on-disk content is always
            // known and no further backups are created.
            try manager.writeActive("v2")
            try manager.writeActive("v3")
            #expect(manager.readActive() == "v3")

            let backups = try backupURLs(besideClaudeMd: claudeMd)
            #expect(backups.count == 1)
            #expect(try String(contentsOf: firstBackup, encoding: .utf8) == "original")
        }
    }

    /// Externally drifted content (written by some other process after the app's
    /// last write) is unknown to the manager and is backed up before being
    /// overwritten, even though the app already wrote earlier in the session.
    /// This is the practically most relevant data-loss case.
    @Test
    func externalDriftIsBackedUpBeforeOverwrite() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            // The app writes its own content first. No backup for a fresh path.
            try manager.writeActive("app v1")
            #expect(manager.latestBackupURL() == nil)

            // An external process replaces the file behind the app's back.
            try "externally edited".write(to: claudeMd, atomically: true, encoding: .utf8)

            // The next app write must preserve the drifted content, because it is
            // unknown to the manager, rather than silently overwriting it.
            try manager.writeActive("app v2")
            #expect(manager.readActive() == "app v2")

            let backups = try backupURLs(besideClaudeMd: claudeMd)
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            #expect(backups.contains("externally edited"))
        }
    }

    /// `read()` distinguishes an absent file from a present but undecodable one,
    /// so callers never confuse the two.
    @Test
    func readDistinguishesAbsentFromUndecodable() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            #expect(manager.read() == .absent)

            // Write bytes that are not valid UTF-8 (a lone continuation byte).
            try Data([0xFF, 0xFE, 0x80]).write(to: claudeMd, options: .atomic)
            #expect(manager.read() == .undecodable)
            #expect(manager.readActive() == nil)

            try manager.writeActive("lesbar")
            #expect(manager.read() == .content("lesbar"))
        }
    }

    /// `latestBackupURL()` selects the newest backup by modification date, so a
    /// backwards clock jump (a backup whose name sorts earlier despite being
    /// created later) does not cause an older backup to be reported as newest.
    @Test
    func latestBackupSelectsNewestByModificationDate() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let directory = claudeMd.deletingLastPathComponent()
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            // Two backup sidecars whose names sort opposite to their real age:
            // the lexicographically smaller name is the more recently modified.
            let older = directory.appendingPathComponent("CLAUDE.md.backup-20990101-000000-000")
            let newer = directory.appendingPathComponent("CLAUDE.md.backup-19990101-000000-000")
            try "alt".write(to: older, atomically: true, encoding: .utf8)
            try "neu".write(to: newer, atomically: true, encoding: .utf8)

            let past = Date(timeIntervalSince1970: 1_000)
            let now = Date()
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: older.path)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)

            let latest = try #require(manager.latestBackupURL())
            #expect(try String(contentsOf: latest, encoding: .utf8) == "neu")
        }
    }

    // MARK: - No data loss

    /// Repeated writes never lose or interleave data: the active file always
    /// holds exactly the most recently written content, with no truncation or
    /// leftover bytes from a longer previous version.
    @Test
    func repeatedWritesNeverLoseData() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            let longContent = String(repeating: "Zeile mit Inhalt äöü ß\n", count: 500)
            let shortContent = "kurz"

            try manager.writeActive(longContent)
            #expect(manager.readActive() == longContent)

            // Overwriting a long file with a short one must leave no trailing
            // remnants of the longer version.
            try manager.writeActive(shortContent)
            #expect(manager.readActive() == shortContent)

            // And growing again restores full fidelity.
            try manager.writeActive(longContent)
            #expect(manager.readActive() == longContent)
        }
    }

    /// After atomic replacement no temporary sidecar files remain in the target
    /// directory. Because every write here is app-driven on a fresh path, the
    /// manager always knows what is on disk and creates no backups at all.
    @Test
    func leavesNoTemporaryFilesBehind() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            try manager.writeActive("v1")
            try manager.writeActive("v2")
            try manager.writeActive("v3")

            let directory = claudeMd.deletingLastPathComponent()
            let entries = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
            let leftoverTemporaries = entries.filter {
                $0.lastPathComponent.hasPrefix(".CLAUDE.md.")
                    && $0.lastPathComponent.hasSuffix(".tmp")
            }
            #expect(leftoverTemporaries.isEmpty)

            // The active file remains; no backups are created for app-driven
            // writes whose content the manager already knows.
            #expect(entries.contains { $0.lastPathComponent == "CLAUDE.md" })
            #expect(try backupURLs(besideClaudeMd: claudeMd).isEmpty)
        }
    }
}
