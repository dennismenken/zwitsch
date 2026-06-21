import Foundation
import Testing

@testable import Zwitsch

/// Focused tests for `ProfileLibrary`.
///
/// Every test injects a fresh temporary root directory and a temporary
/// `claudeMdURL`, so neither the real Application Support library nor the user's
/// actual `~/.claude/CLAUDE.md` is ever read or written. The temporary tree is
/// removed when the test body finishes.
@MainActor
struct ProfileLibraryTests {
    /// Creates a unique temporary directory, runs `body` with it, and removes
    /// the directory afterwards regardless of how `body` returns.
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileLibraryTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

    /// Builds a freshly loaded library rooted under `root`, with separate
    /// subpaths for the on-disk library and the canonical active file so the two
    /// never overlap.
    private func makeLibrary(in root: URL) -> (library: ProfileLibrary, claudeMd: URL) {
        let claudeMd =
            root
            .appendingPathComponent("active", isDirectory: true)
            .appendingPathComponent("CLAUDE.md", isDirectory: false)
        let library = ProfileLibrary(
            rootDirectory: root.appendingPathComponent("lib", isDirectory: true),
            claudeMdURL: claudeMd
        )
        library.load()
        return (library, claudeMd)
    }

    // MARK: - createProfile

    @Test
    func createProfileAddsProfileWithContentButNoActivation() {
        withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            #expect(library.profiles.isEmpty)
            #expect(library.activeProfileID == nil)

            let profile = library.createProfile(name: "Arbeit", content: "# Arbeit")

            #expect(library.profiles.count == 1)
            #expect(library.profiles.first?.id == profile.id)
            #expect(library.profiles.first?.name == "Arbeit")
            // The literal content is stored verbatim and retrievable.
            #expect(library.content(of: profile.id) == "# Arbeit")
            // Creating a profile never activates it on its own.
            #expect(library.activeProfileID == nil)
            // Creating a profile must not touch the canonical active file.
            #expect(FileManager.default.fileExists(atPath: claudeMd.path) == false)
        }
    }

    @Test
    func createProfileDefaultsToEmptyContent() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Leer")
            #expect(library.content(of: profile.id) == "")
        }
    }

    @Test
    func createProfileAssignsDistinctIdentities() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let first = library.createProfile(name: "Eins", content: "a")
            let second = library.createProfile(name: "Zwei", content: "b")

            #expect(first.id != second.id)
            #expect(library.profiles.count == 2)
            #expect(library.content(of: first.id) == "a")
            #expect(library.content(of: second.id) == "b")
        }
    }

    // MARK: - rename

    @Test
    func renameChangesNameAndPersistsAcrossReload() {
        withTemporaryDirectory { root in
            let claudeMd =
                root
                .appendingPathComponent("active", isDirectory: true)
                .appendingPathComponent("CLAUDE.md", isDirectory: false)
            let libRoot = root.appendingPathComponent("lib", isDirectory: true)

            let library = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            library.load()
            let profile = library.createProfile(name: "Alt", content: "x")

            library.rename(profile.id, to: "Neu")
            #expect(library.profiles.first?.name == "Neu")

            // The rename survives a reload from disk.
            let reopened = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            reopened.load()
            #expect(reopened.profiles.first?.name == "Neu")
        }
    }

    @Test
    func renameUnknownIdIsANoOp() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Bleibt", content: "x")

            library.rename(UUID(), to: "Egal")

            #expect(library.profiles.count == 1)
            #expect(library.profiles.first?.name == "Bleibt")
            #expect(library.profiles.first?.id == profile.id)
        }
    }

    // MARK: - delete

    @Test
    func deleteRemovesProfileAndOnDiskData() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let keep = library.createProfile(name: "Behalten", content: "k")
            let drop = library.createProfile(name: "Loeschen", content: "d")
            #expect(library.profiles.count == 2)

            library.delete(drop.id)

            #expect(library.profiles.count == 1)
            #expect(library.profiles.first?.id == keep.id)
            // The remaining profile is intact.
            #expect(library.content(of: keep.id) == "k")
            // The deleted profile's content is gone.
            #expect(library.content(of: drop.id) == "")
        }
    }

    @Test
    func deleteActiveProfileClearsActivationButPreservesCanonicalFile() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "Inhalt")
            try library.setActive(profile.id)
            #expect(library.activeProfileID == profile.id)

            library.delete(profile.id)

            #expect(library.profiles.isEmpty)
            #expect(library.activeProfileID == nil)
            // The canonical file content is intentionally left in place so the
            // user's currently effective CLAUDE.md is never silently removed.
            let preserved = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(preserved == "Inhalt")
        }
    }

    @Test
    func deleteUnknownIdIsANoOp() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Da", content: "x")

            library.delete(UUID())

            #expect(library.profiles.count == 1)
            #expect(library.profiles.first?.id == profile.id)
        }
    }

    // MARK: - importExistingClaudeMd

    @Test
    func importExistingClaudeMdSeedsStandardProfileWhenFileHasContent() throws {
        try withTemporaryDirectory { root in
            let claudeMd =
                root
                .appendingPathComponent("active", isDirectory: true)
                .appendingPathComponent("CLAUDE.md", isDirectory: false)
            try FileManager.default.createDirectory(
                at: claudeMd.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "Bestehender Inhalt".write(to: claudeMd, atomically: true, encoding: .utf8)

            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib", isDirectory: true),
                claudeMdURL: claudeMd
            )
            // load() seeds from the existing file when the library is empty.
            library.load()

            let standard = try #require(library.profiles.first)
            #expect(library.profiles.count == 1)
            #expect(standard.name == "Standard")
            // The seeded profile becomes the active one and carries the verbatim
            // content of the pre-existing file.
            #expect(library.activeProfileID == standard.id)
            #expect(library.content(of: standard.id) == "Bestehender Inhalt")
        }
    }

    @Test
    func importExistingClaudeMdDoesNothingWhenFileIsAbsent() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            // No CLAUDE.md exists at the injected path, so nothing is imported.
            #expect(library.profiles.isEmpty)
            #expect(library.activeProfileID == nil)
        }
    }

    @Test
    func importExistingClaudeMdDoesNotSeedWhenLibraryIsNotEmpty() throws {
        try withTemporaryDirectory { root in
            let claudeMd =
                root
                .appendingPathComponent("active", isDirectory: true)
                .appendingPathComponent("CLAUDE.md", isDirectory: false)
            try FileManager.default.createDirectory(
                at: claudeMd.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            // Load the library while no external CLAUDE.md exists yet, so the
            // automatic seeding inside load() finds nothing and the library
            // becomes non-empty solely through an explicit user profile.
            let library = ProfileLibrary(
                rootDirectory: root.appendingPathComponent("lib", isDirectory: true),
                claudeMdURL: claudeMd
            )
            library.load()
            library.createProfile(name: "Eigen", content: "y")
            #expect(library.profiles.count == 1)

            // Only now does an external CLAUDE.md appear. A non-empty library
            // must not import it as a second "Standard" profile.
            try "Externer Inhalt".write(to: claudeMd, atomically: true, encoding: .utf8)

            library.importExistingClaudeMd()
            #expect(library.profiles.count == 1)
            #expect(library.profiles.contains { $0.name == "Standard" } == false)
        }
    }

    // MARK: - updateContent

    @Test
    func updateContentSnapshotsChangesAndDeduplicatesNoOps() throws {
        try withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Verlauf", content: "v1")
            // No snapshot exists yet; createProfile does not snapshot.
            #expect(library.versionStore(for: profile.id).versions().isEmpty)

            try library.updateContent(of: profile.id, to: "v2")
            try library.updateContent(of: profile.id, to: "v2")  // identical, skipped
            try library.updateContent(of: profile.id, to: "v3")

            let versions = library.versionStore(for: profile.id).versions()
            // Only the two real changes produced snapshots.
            #expect(versions.count == 2)
            #expect(library.content(of: profile.id) == "v3")
        }
    }

    @Test
    func updateContentDoesNotWriteCanonicalFileForInactiveProfile() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Inaktiv", content: "anfang")

            try library.updateContent(of: profile.id, to: "geaendert")

            // The profile was never activated, so the canonical file is untouched.
            #expect(FileManager.default.fileExists(atPath: claudeMd.path) == false)
            #expect(library.content(of: profile.id) == "geaendert")
        }
    }

    @Test
    func updateContentWritesCanonicalFileForActiveProfile() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "erste")
            try library.setActive(profile.id)
            let afterActivate = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(afterActivate == "erste")

            try library.updateContent(of: profile.id, to: "zweite")

            // Editing the active profile propagates to the canonical file.
            let afterUpdate = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(afterUpdate == "zweite")
            #expect(library.content(of: profile.id) == "zweite")
        }
    }

    @Test
    func updateContentForUnknownIdIsANoOp() throws {
        try withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Da", content: "original")

            try library.updateContent(of: UUID(), to: "fremd")

            // The existing profile is unaffected by an update to an unknown id.
            #expect(library.content(of: profile.id) == "original")
        }
    }

    // MARK: - setActive

    @Test
    func setActiveWritesCanonicalFileAndMarksProfileActive() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Ziel", content: "# Ziel")

            try library.setActive(profile.id)

            #expect(library.activeProfileID == profile.id)
            let written = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(written == "# Ziel")
        }
    }

    @Test
    func setActiveSwitchesCanonicalFileBetweenProfiles() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let a = library.createProfile(name: "A", content: "Inhalt A")
            let b = library.createProfile(name: "B", content: "Inhalt B")

            try library.setActive(a.id)
            let afterA = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(afterA == "Inhalt A")

            try library.setActive(b.id)
            #expect(library.activeProfileID == b.id)
            let afterB = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(afterB == "Inhalt B")
        }
    }

    @Test
    func setActiveForUnknownIdIsANoOp() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            library.createProfile(name: "Vorhanden", content: "x")

            try library.setActive(UUID())

            #expect(library.activeProfileID == nil)
            #expect(FileManager.default.fileExists(atPath: claudeMd.path) == false)
        }
    }
}
