import Foundation

/// Watches a single file for external modification using a `DispatchSource`
/// file system object source.
///
/// The watcher reacts to writes, renames, and deletions. Editors frequently
/// replace files atomically (write a temporary file, then rename it over the
/// target), which fires a delete/rename on the original descriptor; in that
/// case the watcher rearms itself on the new file at the same path so drift
/// continues to be detected after such replacements. When the file is briefly
/// absent during a multi-stage replacement, re-arming retries with bounded
/// backoff until the file reappears, so the watcher never goes permanently
/// blind to later changes.
///
/// Thread-safety invariant: the mutable state (`source`, `isRunning`,
/// `pendingRetry`, `generation`) is only ever read or written from `queue`, a
/// private serial dispatch queue. `start()` and `stop()` hop onto that queue
/// before touching any state, and the dispatch source's handlers run on it as
/// well. That serial confinement is what makes the type safe to share across
/// threads, which is expressed here as an unchecked `Sendable` conformance.
///
/// File descriptor ownership: each opened descriptor is owned exclusively by
/// the cancel handler of the source created for it. The handler captures the
/// concrete descriptor value, so an old cancel handler can never close a
/// descriptor that a later `arm()` opened. There is no shared descriptor field
/// whose value could drift between open and close.
final class FileWatcher: @unchecked Sendable {
    private let url: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "de.init4.Zwitsch.FileWatcher")

    private var source: DispatchSourceFileSystemObject?
    private var isRunning = false

    /// Pending re-arm retry, cancelled on teardown so it never fires after the
    /// watcher has been stopped.
    private var pendingRetry: DispatchWorkItem?

    /// Monotonic generation counter. Each `start()` (and each `rearm()` cycle)
    /// bumps it; scheduled retries capture the generation they were created for
    /// and bail out if a newer cycle has superseded them.
    private var generation = 0

    /// Backoff schedule for reopening a path that is momentarily absent during a
    /// multi-stage external replacement.
    private static let retryDelays: [DispatchTimeInterval] = [
        .milliseconds(20),
        .milliseconds(50),
        .milliseconds(100),
        .milliseconds(200),
        .milliseconds(400),
        .milliseconds(800),
    ]

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Begins watching the file. Calling `start()` while already running is a
    /// no-op.
    func start() {
        queue.async { [weak self] in
            self?.arm(retryIndex: 0)
        }
    }

    /// Stops watching and releases the underlying descriptor.
    func stop() {
        queue.sync {
            tearDown()
        }
    }

    // MARK: - Private

    /// Opens the watched path and installs a dispatch source. When the file is
    /// not present yet (for example mid-replacement) it schedules a bounded
    /// backoff retry instead of giving up, so drift detection survives slow or
    /// multi-stage external replacements.
    private func arm(retryIndex: Int) {
        guard !isRunning else { return }

        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // The file is absent right now. Retry with backoff until it
            // reappears rather than remaining permanently stopped.
            scheduleReopen(after: retryIndex)
            return
        }

        let newSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )

        newSource.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = newSource.data
            self.onChange()
            // An atomic replace invalidates the descriptor. Rearm on the path
            // so subsequent external changes are still observed.
            if flags.contains(.delete) || flags.contains(.rename) {
                self.rearm()
            }
        }

        // The cancel handler owns exactly this descriptor by value. It never
        // reads a shared mutable field, so a stale cancel handler can never
        // close a descriptor opened by a later arm().
        newSource.setCancelHandler {
            close(descriptor)
        }

        source = newSource
        isRunning = true
        newSource.resume()
    }

    /// Schedules a backoff retry of `arm()` for a path that is currently absent.
    private func scheduleReopen(after retryIndex: Int) {
        let delays = FileWatcher.retryDelays
        let index = min(retryIndex, delays.count - 1)
        let delay = delays[index]
        let capturedGeneration = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A newer start()/rearm() cycle (or a teardown) supersedes this
            // retry; do nothing if the generation moved on.
            guard self.generation == capturedGeneration else { return }
            guard !self.isRunning else { return }
            self.arm(retryIndex: retryIndex + 1)
        }
        pendingRetry = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func rearm() {
        tearDown()
        // Re-arm immediately. After an atomic replace the new file is already in
        // place, so reopening at once minimises the window in which a rapid
        // follow-up change could be missed. If the file is momentarily absent
        // (a multi-stage replacement), arm() schedules a bounded backoff retry
        // until it reappears, so detection is not lost to a fixed delay either.
        // Dispatched async (not invoked directly) so it runs after the current
        // event handler returns and the cancel of the old source has settled.
        let capturedGeneration = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.generation == capturedGeneration else { return }
            self.arm(retryIndex: 0)
        }
        pendingRetry = work
        queue.async(execute: work)
    }

    private func tearDown() {
        // Invalidate any scheduled retry and any in-flight cycle so nothing
        // re-arms after teardown.
        generation &+= 1
        pendingRetry?.cancel()
        pendingRetry = nil

        guard isRunning else { return }
        isRunning = false
        // Cancelling the source runs its cancel handler on `queue`, which closes
        // the descriptor that source owns. tearDown() never closes a descriptor
        // directly, so ownership stays with the source that opened it.
        source?.cancel()
        source = nil
    }
}
