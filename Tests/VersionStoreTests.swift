import Foundation
import Testing

@testable import Zwitsch

/// Focused tests for `VersionStore`, exercising only its public API.
///
/// Every test runs against a freshly created temporary profile directory that
/// is removed afterwards, so the real library location is never touched.
struct VersionStoreTests {
    /// Creates a unique temporary directory, runs `body` with a `VersionStore`
    /// rooted at it, and removes the directory afterwards.
    private func withStore<T>(_ body: (VersionStore, URL) throws -> T) rethrows -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VersionStoreTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(VersionStore(profileDirectory: root), root)
    }

    // MARK: - Creating snapshots

    @Test
    func snapshotPersistsContentAndAppearsInVersions() throws {
        try withStore { store, _ in
            #expect(store.versions().isEmpty)

            let version = try store.snapshot(content: "# Titel\n\nErster Inhalt")

            let all = store.versions()
            #expect(all.count == 1)
            #expect(all.first?.id == version.id)
            #expect(store.content(of: version) == "# Titel\n\nErster Inhalt")
        }
    }

    @Test
    func snapshotWritesContentFileUnderVersionsDirectory() throws {
        try withStore { store, root in
            let version = try store.snapshot(content: "Inhalt auf Platte")

            let contentURL =
                root
                .appendingPathComponent("versions", isDirectory: true)
                .appendingPathComponent("\(version.id.uuidString).md", isDirectory: false)
            let onDisk = try? String(contentsOf: contentURL, encoding: .utf8)
            #expect(onDisk == "Inhalt auf Platte")
        }
    }

    // MARK: - Deduplication of automatic snapshots

    @Test
    func autoSnapshotSkipsIdenticalConsecutiveContent() throws {
        try withStore { store, _ in
            let first = try store.snapshot(content: "gleicher Inhalt", isAuto: true)
            let second = try store.snapshot(content: "gleicher Inhalt", isAuto: true)

            // The duplicate auto snapshot is suppressed and the existing newest
            // version is returned, so the count stays at one.
            #expect(store.versions().count == 1)
            #expect(second.id == first.id)
        }
    }

    @Test
    func autoSnapshotRecordsChangedContent() throws {
        try withStore { store, _ in
            try store.snapshot(content: "Stand A", isAuto: true)
            try store.snapshot(content: "Stand A", isAuto: true)  // deduplicated
            try store.snapshot(content: "Stand B", isAuto: true)  // distinct, recorded

            #expect(store.versions().count == 2)
        }
    }

    @Test
    func autoDeduplicationComparesOnlyAgainstNewestVersion() throws {
        try withStore { store, _ in
            // Dedup is defined against the most recent version, not the whole
            // history. Re-introducing earlier content after a change records a
            // new snapshot rather than collapsing into the older identical one.
            try store.snapshot(content: "A", isAuto: true)
            try store.snapshot(content: "B", isAuto: true)
            try store.snapshot(content: "A", isAuto: true)

            #expect(store.versions().count == 3)
        }
    }

    @Test
    func explicitSnapshotOfIdenticalContentIsAlwaysRecorded() throws {
        try withStore { store, _ in
            let auto = try store.snapshot(content: "Meilenstein-Inhalt", isAuto: true)
            // A deliberate (non-auto) snapshot is never silently dropped, even
            // when its content matches the newest version.
            let explicit = try store.snapshot(content: "Meilenstein-Inhalt", name: "Meilenstein")

            #expect(store.versions().count == 2)
            #expect(explicit.id != auto.id)
            #expect(explicit.name == "Meilenstein")
        }
    }

    // MARK: - Ordering

    @Test
    func versionsAreReturnedNewestFirst() throws {
        try withStore { store, _ in
            let first = try store.snapshot(content: "eins")
            let second = try store.snapshot(content: "zwei")
            let third = try store.snapshot(content: "drei")

            let ordered = store.versions()
            #expect(ordered.map(\.id) == [third.id, second.id, first.id])
        }
    }

    // MARK: - Restoring

    @Test
    func restoreReturnsExactContentOfSelectedVersion() throws {
        try withStore { store, _ in
            let first = try store.snapshot(content: "Fassung eins")
            let second = try store.snapshot(content: "Fassung zwei")

            #expect(store.restore(first) == "Fassung eins")
            #expect(store.restore(second) == "Fassung zwei")
        }
    }

    @Test
    func restoreDoesNotMutateTheStore() throws {
        try withStore { store, _ in
            let first = try store.snapshot(content: "alt")
            let second = try store.snapshot(content: "neu")

            let restored = store.restore(first)
            #expect(restored == "alt")

            // Restoring is a pure read: the index and its order are unchanged.
            let after = store.versions()
            #expect(after.count == 2)
            #expect(after.map(\.id) == [second.id, first.id])
        }
    }

    @Test
    func contentMatchesRestoreForEveryVersion() throws {
        try withStore { store, _ in
            let a = try store.snapshot(content: "A")
            let b = try store.snapshot(content: "B")

            #expect(store.content(of: a) == store.restore(a))
            #expect(store.content(of: b) == store.restore(b))
        }
    }

    // MARK: - Named snapshots

    @Test
    func namedSnapshotKeepsItsLabel() throws {
        try withStore { store, _ in
            let version = try store.snapshot(content: "Inhalt", name: "Wichtige Fassung")

            #expect(version.name == "Wichtige Fassung")
            #expect(store.versions().first?.name == "Wichtige Fassung")
            // An unnamed snapshot carries no label.
            let plain = try store.snapshot(content: "anderer Inhalt")
            #expect(plain.name == nil)
        }
    }

    @Test
    func renameAssignsAndClearsSnapshotName() throws {
        try withStore { store, _ in
            let version = try store.snapshot(content: "Inhalt", isAuto: true)
            #expect(version.name == nil)

            let named = store.rename(version.id, to: "Erste Marke")
            #expect(named?.name == "Erste Marke")
            #expect(store.versions().first?.name == "Erste Marke")

            // A whitespace-only name clears the label instead of storing blanks.
            let cleared = store.rename(version.id, to: "   ")
            #expect(cleared?.name == nil)
            #expect(store.versions().first?.name == nil)
        }
    }

    @Test
    func renameLeavesCapturedContentUntouched() throws {
        try withStore { store, _ in
            let version = try store.snapshot(content: "Originaler Markdown")
            store.rename(version.id, to: "Markiert")

            // Renaming rewrites only metadata; the literal content is preserved.
            #expect(store.content(of: version) == "Originaler Markdown")
        }
    }

    @Test
    func renameUnknownIdReturnsNil() throws {
        try withStore { store, _ in
            try store.snapshot(content: "Inhalt")
            #expect(store.rename(UUID(), to: "egal") == nil)
        }
    }

    // MARK: - Persistence

    @Test
    func versionsSurviveReopeningTheStore() throws {
        try withStore { store, root in
            let first = try store.snapshot(content: "persistiert A", name: "A")
            let second = try store.snapshot(content: "persistiert B")

            // A second store over the same directory reads the on-disk index.
            let reopened = VersionStore(profileDirectory: root)
            let reloaded = reopened.versions()

            #expect(reloaded.map(\.id) == [second.id, first.id])
            #expect(reopened.content(of: first) == "persistiert A")
            #expect(reloaded.first(where: { $0.id == first.id })?.name == "A")
        }
    }
}
