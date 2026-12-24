import AmooLogging
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private let logger = AmooLogger.forType(RuntimeAllocationLock.self)

/// Serializes choosing a device or a companion port for a new runtime across `amoo env up`
/// processes. Each checked what was free and took it a moment later, so two started together both
/// took the first free one: the same emulator a just-booted AVD came up as, or the same port. It is
/// held only until the choice is in a runtime record, where the next `env up` sees it. The kernel
/// releases it when the process exits.
final class RuntimeAllocationLock: @unchecked Sendable {
    private var descriptor: Int32
    private let mutex = NSLock()

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    static let defaultTimeout: Duration = .seconds(300)

    /// Waits for the lock named `name` in `directory`, polling every 100 ms until `timeout` or cancellation.
    ///
    /// - Parameters:
    ///   - timeoutMessage: Replaces the stock error text.
    ///   - waitingNotice: Written to stderr once if the lock is taken, for a wait long enough to look like a hang.
    static func acquire(
        _ name: String,
        in directory: URL,
        timeout: Duration = RuntimeAllocationLock.defaultTimeout,
        timeoutMessage: String? = nil,
        waitingNotice: String? = nil
    ) async throws -> RuntimeAllocationLock {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: ".allocate-\(name).lock").path
        // Close-on-exec: an emulator `env up` boots while holding the lock would otherwise inherit it
        // and hold it for as long as it runs.
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw EnvError.companionFailed("Cannot open the runtime allocation lock at \(path).")
        }
        let started = ContinuousClock.now
        var waited = false
        do {
            while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EAGAIN else {
                    throw EnvError.companionFailed("Cannot take the runtime allocation lock at \(path).")
                }
                guard started.duration(to: .now) < timeout else {
                    throw EnvError.companionFailed(
                        timeoutMessage ?? "Timed out waiting for another `env up` to choose its \(name)."
                    )
                }
                if !waited {
                    logger.info("Waiting for another env up to choose", context: "lock=\(name)")
                    waited = true
                    if let waitingNotice {
                        FileHandle.standardError.write(Data("\(waitingNotice)\n".utf8))
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            close(descriptor)
            throw error
        }
        if waited {
            logger.info("Took the allocation lock", context: "lock=\(name) waited_ms=\(milliseconds(since: started))")
        }
        return RuntimeAllocationLock(descriptor: descriptor)
    }

    func release() {
        mutex.withLock {
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }

    deinit { release() }
}
