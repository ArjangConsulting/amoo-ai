import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A signal that ends a flow run.
struct FlowSignal: Sendable, Equatable {
    static let interrupt = Self(number: SIGINT, name: "SIGINT")
    static let terminate = Self(number: SIGTERM, name: "SIGTERM")

    let number: Int32
    let name: String

    /// What a shell reports for a process the signal killed: 130 for SIGINT, 143 for SIGTERM.
    var exitCode: Int32 {
        128 + number
    }
}

/// Work given up on because a signal ended the run.
struct FlowInterrupted: Error, CustomStringConvertible {
    var description: String {
        "gave up on it, because a signal ended the run"
    }
}

/// How long after the signal each part of an interrupted run may still take. The run is over within
/// ``finish``, plus ``FlowInterruption/cancellationGrace``, so callers that kill what a signal did not
/// end after 10 seconds still get its report.
enum FlowInterruptionLimit {
    /// A step in flight, and everything before step 1, is cancelled at once.
    static let step = Duration.zero
    /// A `flow_start` in flight may still answer: one cut off leaves a resource nobody will end.
    static let extensionStart = Duration.seconds(3)
    static let terminateApps = Duration.seconds(3)
    static let extensionEnd = Duration.seconds(6)
    static let finish = Duration.seconds(7)
    /// The process kills what it started and exits here, report or not.
    static let exit = Duration.seconds(9)
}

/// Turns SIGINT and SIGTERM into an orderly end of a flow run.
///
/// The first signal stops further steps and puts a time limit on whatever the run still does, through
/// ``limited(to:operation:)``. The same signal again exits at once, killing what the run started. The other
/// one changes nothing: a Ctrl-C followed by a caller's SIGTERM is no demand to skip the cleanup, which
/// ``FlowInterruptionLimit/exit`` bounds anyway. Signals are read by dispatch sources on a queue of their
/// own, never in a signal handler, so a busy or stuck run cannot hold them up.
///
/// Extensions, adb and simctl run in process groups of their own, so a Ctrl-C at the terminal or a signal
/// to amoo's group does not reach them: `flow_end` still has a working extension to talk to.
final class FlowInterruption: @unchecked Sendable {
    /// How long cancelled work gets to stop before the run goes on without it.
    static let cancellationGrace = Duration.milliseconds(500)
    /// Two of one signal this close together are one request: `timeout` signals its child and then the child's
    /// group, and a wrapper may forward a Ctrl-C that the terminal already delivered.
    static let repeatWindow = Duration.milliseconds(500)

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "amoo.flow.interruption", qos: .userInitiated)
    private var received: (signal: FlowSignal, at: ContinuousClock.Instant)?
    /// When each signal first came. Only `queue` touches it.
    private var firstArrivals: [Int32: ContinuousClock.Instant] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private var sources: [any DispatchSourceSignal] = []
    /// Runs that have not written their report yet, one per device.
    private var openRuns = 0

    /// The signal that ended the run, or `nil` while none has.
    var signal: FlowSignal? {
        lock.withLock { received?.signal }
    }

    var isInterrupted: Bool {
        signal != nil
    }

    /// Time since the signal; zero while there is none.
    private var elapsed: Duration {
        lock.withLock { received.map { ContinuousClock.now - $0.at } } ?? .zero
    }

    /// Starts reading SIGINT and SIGTERM instead of dying from them.
    func arm() {
        let created = [FlowSignal.interrupt, .terminate].map { flowSignal in
            // The default action would end the process before a dispatch source sees the signal.
            _ = Foundation.signal(flowSignal.number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: flowSignal.number, queue: queue)
            source.setEventHandler { [weak self] in self?.receive(flowSignal) }
            source.resume()
            return source
        }
        lock.withLock { sources = created }
    }

    /// Gives the signals their default action back. After a signal it does nothing: the process is about
    /// to exit, and the same one again must still end it at once.
    func disarm() {
        let armed = lock.withLock {
            guard received == nil else { return [any DispatchSourceSignal]() }
            defer { sources = [] }
            return sources
        }
        guard !armed.isEmpty else { return }
        armed.forEach { $0.cancel() }
        for flowSignal in [FlowSignal.interrupt, .terminate] {
            _ = Foundation.signal(flowSignal.number, SIG_DFL)
        }
    }

    /// Ends the run as `signal` does, without the process exits a real signal can lead to.
    func interrupt(by signal: FlowSignal) {
        let waiting = lock.withLock {
            guard received == nil else { return [@Sendable () -> Void]() }
            received = (signal, .now)
            defer { observers = [:] }
            return Array(observers.values)
        }
        waiting.forEach { $0() }
    }

    private func receive(_ signal: FlowSignal) {
        let now = ContinuousClock.now
        let firstArrival = firstArrivals[signal.number]
        firstArrivals[signal.number] = firstArrival ?? now
        guard isInterrupted else {
            queue.asyncAfter(deadline: .now() + FlowInterruptionLimit.exit.timeInterval) { [self] in
                exitNow(signal)
            }
            interrupt(by: signal)
            return
        }
        if let firstArrival, now - firstArrival > Self.repeatWindow {
            exitNow(signal)
        }
    }

    /// Notes that a run began, so an exit that cuts it off can say its report is missing.
    func runBegan() {
        lock.withLock { openRuns += 1 }
    }

    /// Notes that a run ended, its report written if it was to have one.
    func runEnded() {
        lock.withLock { openRuns -= 1 }
    }

    /// Ends the process with the run unfinished: first the processes it started, which would outlive it.
    private func exitNow(_ signal: FlowSignal) -> Never {
        ChildProcesses.killAll()
        let unreported = lock.withLock { openRuns }
        if unreported > 0 {
            let reports = unreported == 1 ? "its report was" : "\(unreported) of its reports were"
            writeLastLine("amoo: \(signal.name) ended the flow at once, before \(reports) written.\n")
        }
        _exit(signal.exitCode)
    }

    /// Writes `line` to stderr if it can take it now: a reader that stopped reading, or went away, must not
    /// hold up or change the exit.
    private func writeLastLine(_ line: String) {
        _ = Foundation.signal(SIGPIPE, SIG_IGN)
        var target = pollfd(fd: STDERR_FILENO, events: Int16(POLLOUT), revents: 0)
        guard poll(&target, 1, 0) == 1, target.revents & Int16(POLLOUT) != 0 else { return }
        _ = Array(line.utf8).withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, $0.count) }
    }

    /// Runs `operation` to its end, or, once a signal came, until `limit` after the signal. Then it is
    /// cancelled, given ``cancellationGrace`` to stop, and left behind.
    ///
    /// - Throws: ``FlowInterrupted`` when it was cut off or had no time left to start, whatever it returned
    ///   after that; otherwise what `operation` throws.
    func limited<Value: Sendable>(
        to limit: Duration,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        if isInterrupted, elapsed >= limit {
            throw FlowInterrupted()
        }
        let race = FlowInterruptionRace<Value>()
        let task = Task {
            do {
                try await race.finish(.success(operation()))
            } catch {
                race.finish(.failure(error))
            }
        }
        let observer = observe { [self] in
            queue.asyncAfter(deadline: .now() + max(.zero, limit - elapsed).timeInterval) { [self] in
                guard race.expire() else { return }
                task.cancel()
                queue.asyncAfter(deadline: .now() + Self.cancellationGrace.timeInterval) {
                    race.finish(.failure(FlowInterrupted()))
                }
            }
        }
        defer { lock.withLock { observers[observer] = nil } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.attach($0) }
        } onCancel: {
            task.cancel()
        }
    }

    /// Waits for the signal that ends the run; `false` when the waiting task was cancelled first.
    func signalled() async -> Bool {
        let (signals, continuation) = AsyncStream.makeStream(of: Void.self)
        let observer = observe {
            continuation.yield()
            continuation.finish()
        }
        defer { lock.withLock { observers[observer] = nil } }
        for await _ in signals {
            return true
        }
        return isInterrupted
    }

    /// The limit for the next of `count` calls that share the time up to `limit`, so one that hangs
    /// leaves the others theirs.
    func share(of limit: Duration, among count: Int) -> Duration {
        let elapsed = elapsed
        return elapsed + max(.zero, limit - elapsed) / max(1, count)
    }

    /// Calls `action` when a signal comes, or right away when one has.
    private func observe(_ action: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let late = lock.withLock {
            guard received == nil else { return true }
            observers[id] = action
            return false
        }
        if late {
            action()
        }
        return id
    }
}

/// The first of an operation's result and its cut-off.
private final class FlowInterruptionRace<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var continuation: CheckedContinuation<Value, any Error>?
    private var expired = false

    func attach(_ continuation: CheckedContinuation<Value, any Error>) {
        let ready = lock.withLock {
            if result == nil {
                self.continuation = continuation
            }
            return result
        }
        if let ready {
            continuation.resume(with: ready)
        }
    }

    /// Marks the operation as cut off; `false` when it had already finished.
    func expire() -> Bool {
        lock.withLock {
            guard result == nil else { return false }
            expired = true
            return true
        }
    }

    /// Settles the race. Cancelled work can still report success (a sleep cut short does), so whatever
    /// comes after ``expire()`` counts as interrupted.
    func finish(_ outcome: Result<Value, any Error>) {
        let settled: (waiting: CheckedContinuation<Value, any Error>?, result: Result<Value, any Error>)? = lock
            .withLock {
                guard result == nil else { return nil }
                let final = expired ? .failure(FlowInterrupted()) : outcome
                result = final
                defer { continuation = nil }
                return (continuation, final)
            }
        if let settled {
            settled.waiting?.resume(with: settled.result)
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
