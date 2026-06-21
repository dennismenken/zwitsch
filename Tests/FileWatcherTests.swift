import Foundation
import Testing

@testable import Zwitsch

/// Tests for `FileWatcher`, exercising the re-arm and stop/start lifecycle that
/// the atomic-replace activation path drives. Each test points the watcher at a
/// per-test temporary file so nothing outside the test tree is observed.
struct FileWatcherTests {
    /// Creates a unique temporary directory, runs `body`, then removes it.
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileWatcherTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

    /// Atomically replaces the file at `url` with `content`, mimicking the
    /// editor/activation write path that fires a rename/delete on the watched
    /// descriptor and forces the watcher to rearm.
    private func atomicReplace(_ url: URL, with content: String) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: false)
        try Data(content.utf8).write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    /// Spins the run loop until `predicate` holds or the timeout elapses, so the
    /// watcher's asynchronous callbacks have a chance to fire.
    private func wait(timeout: TimeInterval, until predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// After an atomic replace (which triggers a rearm) the watcher continues to
    /// detect further external changes, proving the descriptor lifecycle survives
    /// the re-arm without the old cancel handler closing the fresh descriptor.
    @Test
    func detectsChangesAfterAtomicReplaceRearm() throws {
        try withTemporaryDirectory { root in
            let file = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            try Data("initial".utf8).write(to: file, options: .atomic)

            let counter = Counter()
            let watcher = FileWatcher(url: file) { counter.increment() }
            watcher.start()
            defer { watcher.stop() }

            // Let the watcher arm on the existing file.
            wait(timeout: 1.0) { false }

            // First atomic replace: fires an event and triggers a rearm.
            try atomicReplace(file, with: "second")
            wait(timeout: 2.0) { counter.value >= 1 }
            #expect(counter.value >= 1)

            // Allow the watcher to finish re-arming on the new file before the
            // next change. Real external edits are not sub-millisecond apart; the
            // point being verified is that the watcher survives the rearm and is
            // not silently disabled by the old cancel handler closing the fresh
            // descriptor.
            let afterFirst = counter.value
            wait(timeout: 0.5) { false }

            // A second atomic replace after the rearm must still be observed,
            // because the new descriptor opened by arm() is the one being watched.
            try atomicReplace(file, with: "third")
            wait(timeout: 2.0) { counter.value > afterFirst }
            #expect(counter.value > afterFirst)
        }
    }

    /// Re-arming survives a brief absence of the file: when the target is missing
    /// at the moment arm() runs, the watcher retries with backoff until the file
    /// reappears and then reports the change.
    @Test
    func reArmsWhenFileBrieflyDisappears() throws {
        try withTemporaryDirectory { root in
            let file = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            try Data("initial".utf8).write(to: file, options: .atomic)

            let counter = Counter()
            let watcher = FileWatcher(url: file) { counter.increment() }
            watcher.start()
            defer { watcher.stop() }
            wait(timeout: 1.0) { false }

            // Delete the file outright, then recreate it shortly after. The
            // watcher must keep retrying and pick the new file up.
            try FileManager.default.removeItem(at: file)
            wait(timeout: 0.3) { false }
            try Data("recreated".utf8).write(to: file, options: .atomic)
            wait(timeout: 1.0) { false }

            let baseline = counter.value
            try atomicReplace(file, with: "after recreation")
            wait(timeout: 2.0) { counter.value > baseline }
            #expect(counter.value > baseline)
        }
    }

    /// Stopping the watcher prevents any further callbacks, and a subsequent
    /// change is not observed once stopped.
    @Test
    func stopHaltsObservation() throws {
        try withTemporaryDirectory { root in
            let file = root.appendingPathComponent("CLAUDE.md", isDirectory: false)
            try Data("initial".utf8).write(to: file, options: .atomic)

            let counter = Counter()
            let watcher = FileWatcher(url: file) { counter.increment() }
            watcher.start()
            wait(timeout: 1.0) { false }
            watcher.stop()

            let afterStop = counter.value
            try atomicReplace(file, with: "changed after stop")
            wait(timeout: 0.5) { false }
            #expect(counter.value == afterStop)
        }
    }
}

/// A minimal thread-safe counter for observing watcher callbacks across queues.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
