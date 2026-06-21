import Foundation
import Testing

@testable import Zwitsch

/// Tests for the model layer using temporary directories so the real library
/// location and the user's CLAUDE.md are never touched.
struct ModelTests {
    /// Creates a unique temporary directory and removes it after `body` runs.
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZwitschTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

    @Test
    func activeFileManagerWritesAtomicallyAndBacksUp() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            // A pre-existing file whose content the manager never wrote.
            try "urspruenglicher Inhalt".write(to: claudeMd, atomically: true, encoding: .utf8)
            let manager = ActiveFileManager(claudeMdURL: claudeMd)

            // The first overwrite captures the unknown original content into a
            // timestamped backup before replacing it.
            try manager.writeActive("erste Fassung")
            #expect(manager.readActive() == "erste Fassung")

            let backupURL = try #require(manager.latestBackupURL())
            #expect(backupURL.lastPathComponent.hasPrefix("CLAUDE.md.backup-"))
            #expect(try String(contentsOf: backupURL, encoding: .utf8) == "urspruenglicher Inhalt")

            // Subsequent app-driven writes whose on-disk predecessor the manager
            // wrote itself create no further backups.
            try manager.writeActive("zweite Fassung")
            try manager.writeActive("dritte Fassung")
            #expect(manager.readActive() == "dritte Fassung")
            let backups = try FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix("CLAUDE.md.backup-") }
            #expect(backups.count == 1)
        }
    }

    @Test
    func versionStoreSnapshotsAndRestores() throws {
        try withTemporaryDirectory { root in
            let store = VersionStore(profileDirectory: root)
            let first = try store.snapshot(content: "Inhalt A", name: "A")
            let second = try store.snapshot(content: "Inhalt B", name: "B")

            let all = store.versions()
            #expect(all.count == 2)
            // Newest first.
            #expect(all.first?.id == second.id)

            #expect(store.content(of: first) == "Inhalt A")
            #expect(store.restore(second) == "Inhalt B")
        }
    }

    @Test
    func versionStoreDeduplicatesConsecutiveAutoSnapshots() throws {
        try withTemporaryDirectory { root in
            let store = VersionStore(profileDirectory: root)
            try store.snapshot(content: "gleich", isAuto: true)
            try store.snapshot(content: "gleich", isAuto: true)
            #expect(store.versions().count == 1)

            try store.snapshot(content: "anders", isAuto: true)
            #expect(store.versions().count == 2)

            // An explicit snapshot of identical content is always recorded.
            try store.snapshot(content: "anders", name: "Meilenstein")
            #expect(store.versions().count == 3)
        }
    }

    @Test
    func versionStoreRenamesAndClearsSnapshotName() throws {
        try withTemporaryDirectory { root in
            let store = VersionStore(profileDirectory: root)
            let version = try store.snapshot(content: "Inhalt", isAuto: true)
            #expect(version.name == nil)

            let named = store.rename(version.id, to: "Meilenstein")
            #expect(named?.name == "Meilenstein")
            #expect(store.versions().first?.name == "Meilenstein")
            // The literal content is untouched by a metadata rename.
            #expect(store.content(of: version) == "Inhalt")

            // Whitespace-only names clear the label rather than storing blanks.
            let cleared = store.rename(version.id, to: "   ")
            #expect(cleared?.name == nil)
            #expect(store.versions().first?.name == nil)

            // Renaming an unknown id is a no-op that reports failure.
            #expect(store.rename(UUID(), to: "x") == nil)
        }
    }

    @MainActor
    @Test
    func updateContentRecordsDeduplicatedSnapshots() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib"),
                claudeMdURL: claudeMd)
            library.load()
            let profile = library.createProfile(name: "Verlauf", content: "v1")

            try library.updateContent(of: profile.id, to: "v2")
            try library.updateContent(of: profile.id, to: "v2")  // no change, no snapshot
            try library.updateContent(of: profile.id, to: "v3")

            let versions = library.versionStore(for: profile.id).versions()
            #expect(versions.count == 2)
            #expect(library.content(of: profile.id) == "v3")
        }
    }

    @MainActor
    @Test
    func deletingActiveProfileResolvesActivation() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib"),
                claudeMdURL: claudeMd)
            library.load()
            let profile = library.createProfile(name: "Aktiv", content: "Inhalt")
            try library.setActive(profile.id)
            #expect(library.activeProfileID == profile.id)

            library.delete(profile.id)
            #expect(library.activeProfileID == nil)
            #expect(library.profiles.isEmpty)
            // The canonical file content is intentionally preserved.
            let preserved = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(preserved == "Inhalt")
        }
    }

    @MainActor
    @Test
    func profileLibraryCreatesAndActivatesProfiles() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("active/CLAUDE.md", isDirectory: false)
            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib"),
                claudeMdURL: claudeMd)
            library.load()
            #expect(library.profiles.isEmpty)

            let profile = library.createProfile(name: "Arbeit", content: "# Arbeit")
            #expect(library.profiles.count == 1)
            #expect(library.content(of: profile.id) == "# Arbeit")

            try library.setActive(profile.id)
            #expect(library.activeProfileID == profile.id)

            let written = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(written == "# Arbeit")
        }
    }

    @MainActor
    @Test
    func profileLibraryPersistsAcrossReload() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("active/CLAUDE.md", isDirectory: false)
            let libRoot = root.appendingPathComponent("lib", isDirectory: true)

            let library = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            library.load()
            let profile = library.createProfile(name: "Persistenz", content: "Daten")
            try library.setActive(profile.id)

            let reopened = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            reopened.load()
            #expect(reopened.profiles.count == 1)
            #expect(reopened.profiles.first?.name == "Persistenz")
            #expect(reopened.activeProfileID == profile.id)
            #expect(reopened.content(of: profile.id) == "Daten")
        }
    }

    @MainActor
    @Test
    func profileLibraryImportsExistingClaudeMd() throws {
        try withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            try "Bestehender Inhalt".write(to: claudeMd, atomically: true, encoding: .utf8)

            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib"),
                claudeMdURL: claudeMd)
            library.load()

            #expect(library.profiles.count == 1)
            #expect(library.profiles.first?.name == "Standard")
            #expect(library.activeProfileID == library.profiles.first?.id)
        }
    }

    @MainActor
    @Test
    func profileLibraryRenameAndDelete() {
        withTemporaryDirectory { root in
            let claudeMd = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib"),
                claudeMdURL: claudeMd)
            library.load()

            let profile = library.createProfile(name: "Alt", content: "x")
            library.rename(profile.id, to: "Neu")
            #expect(library.profiles.first?.name == "Neu")

            library.delete(profile.id)
            #expect(library.profiles.isEmpty)
        }
    }
}
