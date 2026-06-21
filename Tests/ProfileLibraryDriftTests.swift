import Foundation
import Testing

@testable import Zwitsch

/// Tests for the drift reconciliation and corrupt-index recovery behaviors of
/// `ProfileLibrary`. Every test injects a temporary root and a temporary
/// canonical file so the real library and the user's `~/.claude/CLAUDE.md` are
/// never touched.
@MainActor
struct ProfileLibraryDriftTests {
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileLibraryDriftTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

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

    // MARK: - Drift detection and capture

    /// An external modification of the active file with a non-empty library is
    /// detected, captured losslessly as a recovery snapshot before any later
    /// write, and surfaced as pending drift.
    @Test
    func externalChangeIsDetectedAndCapturedAsSnapshot() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "app stand")
            try library.setActive(profile.id)
            #expect(library.pendingDrift == nil)

            // Simulate an external process replacing the canonical file.
            try "extern editiert".write(to: claudeMd, atomically: true, encoding: .utf8)

            let detected = library.reconcileExternalChange()
            #expect(detected)
            #expect(library.pendingDrift?.profileID == profile.id)
            #expect(library.pendingDrift?.externalContent == "extern editiert")

            // The external content must exist as a non-auto recovery snapshot so it
            // is never lost by a later writeActive.
            let snapshots = library.versionStore(for: profile.id).versions()
            let captured = snapshots.compactMap { version in
                library.versionStore(for: profile.id).content(of: version)
            }
            #expect(captured.contains("extern editiert"))
        }
    }

    /// An app-initiated write does not produce a spurious drift notification: the
    /// on-disk content equals what the app last wrote, so reconciliation is a
    /// no-op.
    @Test
    func appInitiatedWriteProducesNoDrift() throws {
        try withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "erste")
            try library.setActive(profile.id)

            // A normal edit propagates to the canonical file through the app.
            try library.updateContent(of: profile.id, to: "zweite")

            // The watcher would fire here; reconciliation must recognise the
            // content as the app's own and report no drift.
            let detected = library.reconcileExternalChange()
            #expect(!detected)
            #expect(library.pendingDrift == nil)
        }
    }

    /// Adopting pending drift writes the external content into the active profile
    /// and clears the marker.
    @Test
    func adoptingDriftMovesExternalContentIntoProfile() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "app stand")
            try library.setActive(profile.id)

            try "extern".write(to: claudeMd, atomically: true, encoding: .utf8)
            #expect(library.reconcileExternalChange())

            try library.adoptPendingDrift()
            #expect(library.pendingDrift == nil)
            #expect(library.content(of: profile.id) == "extern")
        }
    }

    /// Discarding pending drift restores the app's stored content back to the
    /// canonical file and clears the marker.
    @Test
    func discardingDriftRestoresAppContent() throws {
        try withTemporaryDirectory { root in
            let (library, claudeMd) = makeLibrary(in: root)
            let profile = library.createProfile(name: "Aktiv", content: "app stand")
            try library.setActive(profile.id)

            try "extern".write(to: claudeMd, atomically: true, encoding: .utf8)
            #expect(library.reconcileExternalChange())

            try library.discardPendingDrift()
            #expect(library.pendingDrift == nil)
            // The canonical file holds the app's content again.
            let onDisk = try String(contentsOf: claudeMd, encoding: .utf8)
            #expect(onDisk == "app stand")
            // The external content remains recoverable in the version history.
            let captured = library.versionStore(for: profile.id).versions().map {
                library.versionStore(for: profile.id).content(of: $0)
            }
            #expect(captured.contains("extern"))
        }
    }

    // MARK: - setActive displaced-content protection

    /// Switching profiles snapshots the displaced (previously active) content into
    /// the profile it belonged to, so the overwritten state stays recoverable.
    @Test
    func setActiveSnapshotsDisplacedPreviousProfileContent() throws {
        try withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            let a = library.createProfile(name: "A", content: "Inhalt A")
            let b = library.createProfile(name: "B", content: "Inhalt B")

            try library.setActive(a.id)
            try library.setActive(b.id)  // displaces "Inhalt A" written by A

            // A's displaced content is preserved in A's own version history.
            let aSnapshots = library.versionStore(for: a.id).versions().map {
                library.versionStore(for: a.id).content(of: $0)
            }
            #expect(aSnapshots.contains("Inhalt A"))
        }
    }

    // MARK: - Corrupt index recovery

    /// A corrupt `library.json` is quarantined and the profiles still on disk are
    /// recovered, rather than silently orphaning every profile.
    @Test
    func corruptIndexIsQuarantinedAndProfilesRecovered() throws {
        try withTemporaryDirectory { root in
            let libRoot = root.appendingPathComponent("lib", isDirectory: true)
            let claudeMd = root.appendingPathComponent("active/CLAUDE.md", isDirectory: false)

            // Build a library with two profiles, then reopen it from disk.
            let library = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            library.load()
            let a = library.createProfile(name: "Eins", content: "Inhalt eins")
            let b = library.createProfile(name: "Zwei", content: "Inhalt zwei")
            #expect(library.profiles.count == 2)

            // Corrupt the index file on disk.
            let indexURL = libRoot.appendingPathComponent("library.json", isDirectory: false)
            try Data("{ this is not valid json".utf8).write(to: indexURL, options: .atomic)

            // A fresh library over the same root must recover, not wipe.
            let reopened = ProfileLibrary(rootDirectory: libRoot, claudeMdURL: claudeMd)
            reopened.load()

            #expect(reopened.indexLoadFailed == false)
            #expect(reopened.profiles.count == 2)
            let recoveredIDs = Set(reopened.profiles.map(\.id))
            #expect(recoveredIDs.contains(a.id))
            #expect(recoveredIDs.contains(b.id))
            // The literal content of each recovered profile is intact.
            #expect(reopened.content(of: a.id) == "Inhalt eins")
            #expect(reopened.content(of: b.id) == "Inhalt zwei")

            // The corrupt file was preserved (quarantined) rather than overwritten.
            let entries = try FileManager.default.contentsOfDirectory(
                at: libRoot,
                includingPropertiesForKeys: nil
            )
            #expect(entries.contains { $0.lastPathComponent.hasPrefix("library.json.corrupt-") })
        }
    }

    /// A missing index file is a benign first run and never sets the load-failure
    /// flag.
    @Test
    func missingIndexIsBenignFirstRun() {
        withTemporaryDirectory { root in
            let (library, _) = makeLibrary(in: root)
            #expect(library.indexLoadFailed == false)
            #expect(library.profiles.isEmpty)
        }
    }
}
